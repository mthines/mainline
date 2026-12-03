// Amp personal plugin: records which thread opened a PR, for Mainline's Run Prompt picker
// to offer "Continue session" on later (see docs/agents.md § Session reuse and
// hooks/README.md for install instructions).
//
// Install at ~/.config/amp/plugins/mainline-session-capture.ts (personal scope, so it fires
// for every repo you work in, not just one project) — install-amp-plugin.sh does this.
//
// Quiet background capture only: no UI, no transcript messages, just a debug log line.
// Writes the same ~/.config/mainline/sessions.json file the Claude Code capture hook writes,
// atomically (temp file + rename), so the two can run concurrently without corrupting it.
import { existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs"
import { homedir } from "node:os"
import { dirname, join } from "node:path"
import { randomUUID } from "node:crypto"
import type { PluginAPI, ToolResultEvent } from "@ampcode/plugin"

export const description = "Records which Amp thread created a PR, so Mainline can resume it."

const SESSIONS_PATH = join(homedir(), ".config", "mainline", "sessions.json")
const MAX_ENTRIES = 500
// What `gh pr create` prints on success.
const PR_URL_RE = /https:\/\/github\.com\/([^/\s]+)\/([^/\s]+)\/pull\/(\d+)/

interface SessionEntry {
  agent: string
  sessionId: string
  recordedAt: string
}
interface SessionRegistry {
  version: number
  sessions: Record<string, SessionEntry>
}

function loadRegistry(path: string): SessionRegistry {
  try {
    const data = JSON.parse(readFileSync(path, "utf-8"))
    if (data && typeof data === "object" && data.sessions && typeof data.sessions === "object") {
      return data as SessionRegistry
    }
  } catch {
    // Missing, unreadable, or not JSON — start fresh, same as Mainline's own loader.
  }
  return { version: 1, sessions: {} }
}

function saveRegistry(path: string, registry: SessionRegistry): void {
  mkdirSync(dirname(path), { recursive: true })
  // Atomic write: temp file + rename, so a concurrent reader (Mainline, or the Claude Code
  // capture hook writing the same file from another process) never sees a partial file.
  const tmpPath = join(dirname(path), `.sessions-${randomUUID()}.json.tmp`)
  writeFileSync(tmpPath, JSON.stringify(registry, null, 2), "utf-8")
  renameSync(tmpPath, path)
}

/** Extracts "owner/repo" (lowercased) and the PR number from `gh pr create`'s stdout, or
 * null when there is no PR URL in it (a failed create, or output this plugin ignores). */
export function extractPR(stdout: string): { repo: string; number: number } | null {
  const match = PR_URL_RE.exec(stdout ?? "")
  if (!match) return null
  const [, owner, repo, number] = match
  return { repo: `${owner}/${repo}`.toLowerCase(), number: Number(number) }
}

/** Pulls the tool's stdout-ish text out of a `tool.result` event's `output`, which can be a
 * plain string or an array of content blocks (only `type: "text"` blocks carry text). */
export function outputText(output: unknown): string {
  if (typeof output === "string") return output
  if (Array.isArray(output)) {
    return output
      .filter((block): block is { type: "text"; text: string } => block && (block as { type?: string }).type === "text")
      .map((block) => block.text)
      .join("\n")
  }
  return ""
}

/** Pure: builds the registry to save, given its current contents. Separated from the Amp
 * event handler so it can be exercised directly by --self-test, with no real file I/O. */
export function recordSession(
  registry: SessionRegistry,
  repo: string,
  number: number,
  sessionId: string,
  now: Date = new Date(),
): SessionRegistry {
  const key = `${repo.toLowerCase()}#${number}`
  const sessions = { ...registry.sessions, [key]: { agent: "amp", sessionId, recordedAt: now.toISOString() } }
  const entries = Object.entries(sessions)
  if (entries.length > MAX_ENTRIES) {
    entries.sort((a, b) => (a[1].recordedAt < b[1].recordedAt ? -1 : 1))
    for (const [k] of entries.slice(0, entries.length - MAX_ENTRIES)) delete sessions[k]
  }
  return { version: registry.version || 1, sessions }
}

export default function (amp: PluginAPI) {
  amp.on("tool.result", async (event: ToolResultEvent, ctx) => {
    if (event.status !== "done") return
    const shellCommand = amp.helpers.shellCommandFromToolCall(event as unknown as Parameters<typeof amp.helpers.shellCommandFromToolCall>[0])
    if (!shellCommand?.command.includes("gh pr create")) return
    const pr = extractPR(outputText(event.output))
    if (!pr) return

    try {
      const registry = loadRegistry(SESSIONS_PATH)
      const next = recordSession(registry, pr.repo, pr.number, ctx.thread.id)
      saveRegistry(SESSIONS_PATH, next)
      ctx.logger.log(`mainline-session-capture: recorded ${pr.repo}#${pr.number} -> ${ctx.thread.id}`)
    } catch (err) {
      // Quiet background capture: never surface a failure to the thread.
      ctx.logger.log(`mainline-session-capture: failed to record session: ${err}`)
    }
  })
}

// --self-test: run with `bun mainline-session-capture.ts --self-test` or
// `node mainline-session-capture.ts --self-test` (Node 26+ strips TS types natively),
// exercised by checks.yaml AC-6. No real file writes, no live Amp event — just the pure
// extraction/record logic a mocked `gh pr create` tool-result event and thread id would
// drive. This file is only ever run directly (never imported), so no module-system check.
if (process.argv.includes("--self-test")) {
  const assert = (cond: unknown, msg: string) => {
    if (!cond) throw new Error(`SELF-TEST FAILED: ${msg}`)
  }

  const stdout = "Creating pull request for feature-branch into main in Acme/Widgets\n\n" +
    "https://github.com/Acme/Widgets/pull/42\n"
  assert(outputText(stdout) === stdout, "outputText passes a plain string through")
  assert(
    outputText([{ type: "text", text: stdout }, { type: "image", data: "x", mimeType: "image/png" }]) === stdout,
    "outputText extracts text blocks and ignores non-text ones",
  )

  const pr = extractPR(stdout)
  assert(pr !== null && pr.repo === "acme/widgets" && pr.number === 42,
    "extractPR finds owner/repo (lowercased) and the PR number")
  assert(extractPR("aborted: no commits between main and HEAD\n") === null,
    "extractPR returns null when there is no PR URL")

  let registry: SessionRegistry = { version: 1, sessions: {} }
  registry = recordSession(registry, "Acme/Widgets", 42, "T-abc-123", new Date("2026-01-01T00:00:00Z"))
  const entry = registry.sessions["acme/widgets#42"]
  assert(entry !== undefined, "records under the lowercased owner/repo#number key")
  assert(entry.agent === "amp" && entry.sessionId === "T-abc-123", "records agent amp and the thread id")

  registry = recordSession(registry, "acme/other-repo", 7, "T-second", new Date("2026-01-02T00:00:00Z"))
  assert(
    "acme/widgets#42" in registry.sessions && "acme/other-repo#7" in registry.sessions,
    "a second PR does not overwrite the first",
  )

  // eslint-disable-next-line no-console
  console.log("SELF-TEST OK")
}
