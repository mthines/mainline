#!/usr/bin/env python3
"""Claude Code PostToolUse hook: records which session opened a PR.

Install as a PostToolUse hook matching the Bash tool (see hooks/README.md). On every Bash
call, Claude Code pipes a JSON payload to this script's stdin
(https://code.claude.com/docs/en/hooks#posttooluse-input). This script:

  1. Does nothing unless the call ran `gh pr create` and succeeded with a PR URL in its
     stdout — the common case, so it must be fast and silent.
  2. Parses the PR's owner/repo/number from that URL.
  3. Upserts ~/.config/mainline/sessions.json with this session's id, atomically (so
     Mainline reading the file concurrently never sees a half-written file).

Mainline reads this file to resume the session when running a prompt on the PR later
(Settings -> Prompts -> Session reuse). Nothing is written back to the PR or to Claude
Code's own state; this is a plain local JSON file.

Never raises past its own main(): any unexpected input just exits 0, so a malformed or
unexpected hook payload can never surface as a Claude Code hook error.
"""
import json
import os
import re
import sys
import tempfile
from datetime import datetime, timezone

SESSIONS_PATH = os.path.expanduser("~/.config/mainline/sessions.json")
MAX_ENTRIES = 500

# What `gh pr create` prints on success: a bare PR URL, generally on its own line, possibly
# followed by other output (e.g. a "Creating pull request..." progress line before it, or a
# warning after). Takes the first match.
PR_URL_RE = re.compile(r"https://github\.com/([^/\s]+)/([^/\s]+)/pull/(\d+)")


def load_registry(path):
    try:
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
    except (FileNotFoundError, json.JSONDecodeError, OSError):
        return {"version": 1, "sessions": {}}
    if not isinstance(data, dict) or not isinstance(data.get("sessions"), dict):
        return {"version": 1, "sessions": {}}
    return data


def save_registry(path, registry):
    """Atomic write: a concurrent reader (Mainline) never sees a partial file."""
    directory = os.path.dirname(path)
    os.makedirs(directory, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(dir=directory, prefix=".sessions-", suffix=".json.tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(registry, f, indent=2, sort_keys=True)
        os.replace(tmp_path, path)
    except Exception:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
        raise


def record_session(repo, number, agent, session_id, now=None, path=SESSIONS_PATH):
    """Pure-ish: takes the registry dict in, returns the registry dict to save (caller
    saves it) so this is testable without touching the filesystem."""
    registry = load_registry(path)
    sessions = registry.setdefault("sessions", {})
    key = "%s#%d" % (repo.lower(), number)
    sessions[key] = {
        "agent": agent,
        "sessionId": session_id,
        "recordedAt": (now or datetime.now(timezone.utc)).strftime("%Y-%m-%dT%H:%M:%SZ"),
    }
    if len(sessions) > MAX_ENTRIES:
        oldest = sorted(sessions.items(), key=lambda kv: kv[1].get("recordedAt", ""))
        for k, _ in oldest[: len(sessions) - MAX_ENTRIES]:
            del sessions[k]
    return registry


def extract_pr(stdout_text):
    """owner/repo (lowercased) and the PR number from the first PR URL in `stdout_text`,
    or None when there is no such URL (a failed `gh pr create`, or output this hook does
    not need to act on)."""
    match = PR_URL_RE.search(stdout_text or "")
    if not match:
        return None
    owner, repo, number = match.groups()
    return "%s/%s" % (owner, repo), int(number)


def handle_payload(payload, path=SESSIONS_PATH, now=None):
    """Returns the registry that was saved, or None when nothing was recorded. Separated
    from main() so --self-test can exercise it without stdin or disk writes of its own."""
    if payload.get("tool_name") != "Bash":
        return None
    command = (payload.get("tool_input") or {}).get("command") or ""
    if "gh pr create" not in command:
        return None
    tool_response = payload.get("tool_response")
    stdout = tool_response.get("stdout", "") if isinstance(tool_response, dict) else ""
    pr = extract_pr(stdout)
    if pr is None:
        return None
    repo, number = pr
    session_id = payload.get("session_id")
    if not session_id:
        return None
    registry = record_session(repo, number, "claude", session_id, now=now, path=path)
    save_registry(path, registry)
    return registry


def main():
    try:
        raw = sys.stdin.read()
        payload = json.loads(raw) if raw.strip() else {}
        handle_payload(payload)
    except Exception:
        # Never surface a hook error to the Claude Code transcript for a background capture.
        pass
    sys.exit(0)


def self_test():
    """Exercised by `checks.yaml` AC-4/AC-5 — no network, no real ~/.config writes."""
    import shutil

    tmp_dir = tempfile.mkdtemp(prefix="mainline-hook-selftest-")
    try:
        sessions_path = os.path.join(tmp_dir, "sessions.json")

        # AC-4: a successful `gh pr create` records the session.
        payload = {
            "session_id": "sess-abc-123",
            "cwd": "/Users/alice/code/widgets",
            "tool_name": "Bash",
            "tool_input": {"command": "gh pr create --fill --title 'Add thing'"},
            "tool_response": {
                "stdout": "Creating pull request for feature-branch into main in Acme/Widgets\n\n"
                "https://github.com/Acme/Widgets/pull/42\n",
                "stderr": "",
                "interrupted": False,
                "isImage": False,
            },
        }
        result = handle_payload(payload, path=sessions_path)
        assert result is not None, "a gh pr create with a PR URL must record a session"
        with open(sessions_path, "r", encoding="utf-8") as f:
            saved = json.load(f)
        entry = saved["sessions"].get("acme/widgets#42")
        assert entry is not None, "key must be lowercased owner/repo#number"
        assert entry["agent"] == "claude" and entry["sessionId"] == "sess-abc-123", \
            "must record the agent and session id"

        # AC-5: no PR URL in the output -> silent no-op, file unchanged.
        before = json.load(open(sessions_path, encoding="utf-8"))
        no_url_payload = {
            "session_id": "sess-other",
            "cwd": "/tmp",
            "tool_name": "Bash",
            "tool_input": {"command": "gh pr create --fill"},
            "tool_response": {"stdout": "", "stderr": "aborted: no commits between main and HEAD\n",
                              "interrupted": False, "isImage": False},
        }
        handle_payload(no_url_payload, path=sessions_path)
        after = json.load(open(sessions_path, encoding="utf-8"))
        assert before == after, "no PR URL in stdout must not change the sessions file"

        # Not a `gh pr create` Bash call at all -> also a no-op (fires on every Bash call).
        unrelated_payload = {
            "session_id": "sess-unrelated",
            "cwd": "/tmp",
            "tool_name": "Bash",
            "tool_input": {"command": "ls -la"},
            "tool_response": {"stdout": "total 0\n", "stderr": "", "interrupted": False, "isImage": False},
        }
        handle_payload(unrelated_payload, path=sessions_path)
        after2 = json.load(open(sessions_path, encoding="utf-8"))
        assert after == after2, "a Bash call with no gh pr create must not change the sessions file"

        # A second PR for a different repo: both entries survive.
        second = {
            "session_id": "sess-second",
            "cwd": "/tmp",
            "tool_name": "Bash",
            "tool_input": {"command": "gh pr create --fill"},
            "tool_response": {"stdout": "https://github.com/acme/other-repo/pull/7\n",
                              "stderr": "", "interrupted": False, "isImage": False},
        }
        handle_payload(second, path=sessions_path)
        final = json.load(open(sessions_path, encoding="utf-8"))
        assert "acme/widgets#42" in final["sessions"] and "acme/other-repo#7" in final["sessions"], \
            "a second PR must not overwrite the first"

        print("SELF-TEST OK")
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


if __name__ == "__main__":
    if "--self-test" in sys.argv:
        self_test()
    else:
        main()
