/**
 * Replaces pi's footer with the same three lines ccstatusline drew in Claude
 * Code (see ccstatusline/settings.json), so both tools look identical:
 *
 *   Model: Opus 5.5 | Total: 1.8M | ⎇ main | (+12,-4)
 *   Cost: $1.23 | 5h: 51.0% | Reset: 2hr 38m | Weekly: 41.0% | Weekly Reset: 3d 8hr 18m
 *   Context: [███░░░░░░░░░░░░░] 201k/1.0M (20%)
 *
 * Colours are raw 256-colour codes copied from ccstatusline's output rather
 * than pi theme roles, because the point is to match it exactly.
 */

import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { truncateToWidth } from "@earendil-works/pi-tui";

const USAGE_URL = "https://api.anthropic.com/api/oauth/usage";
const USAGE_TTL_MS = 60_000;
const GIT_TTL_MS = 5_000;
const BAR_WIDTH = 16;

const c = (code: number, s: string) => `\x1b[38;5;${code}m${s}\x1b[39m`;
const YELLOW = 178;
const GRAY = 59;
const CYAN = 80;
const GREEN = 70;
const BLUE = 111;
const SEP = c(GRAY, " | ");

export function formatTokens(n: number): string {
	if (n < 1000) return `${n}`;
	if (n < 1_000_000) return `${Math.round(n / 1000)}k`;
	return `${(n / 1_000_000).toFixed(1)}M`;
}

export function formatDuration(ms: number): string {
	const totalMin = Math.max(0, Math.floor(ms / 60_000));
	const d = Math.floor(totalMin / 1440);
	const h = Math.floor((totalMin % 1440) / 60);
	const m = totalMin % 60;
	const parts: string[] = [];
	if (d) parts.push(`${d}d`);
	if (d || h) parts.push(`${h}hr`);
	parts.push(`${m}m`);
	return parts.join(" ");
}

export function contextBar(percent: number): string {
	const filled = Math.min(BAR_WIDTH, Math.max(0, Math.round((percent / 100) * BAR_WIDTH)));
	return "█".repeat(filled) + "░".repeat(BAR_WIDTH - filled);
}

export function parseShortstat(out: string): { ins: number; del: number } {
	const ins = Number(/(\d+) insertion/.exec(out)?.[1] ?? 0);
	const del = Number(/(\d+) deletion/.exec(out)?.[1] ?? 0);
	return { ins, del };
}

type Window = { utilization: number; resets_at: string } | null;
type Usage = { five_hour: Window; seven_day: Window };

export function shortModelName(name: string): string {
	return name.replace(/^Claude\s+/i, "");
}

export default function (pi: ExtensionAPI) {
	let ctxRef: ExtensionContext | undefined;
	let requestRender: () => void = () => {};

	let git: { ins: number; del: number } | null = null;
	let gitAt = 0;
	let gitBusy = false;

	let usage: Usage | null = null;
	let usageAt = 0;
	let usageBusy = false;
	let usageTimer: ReturnType<typeof setInterval> | undefined;

	async function refreshGit(force = false) {
		const ctx = ctxRef;
		if (!ctx || gitBusy || (!force && Date.now() - gitAt < GIT_TTL_MS)) return;
		gitBusy = true;
		try {
			// HEAD covers staged and unstaged edits; fails outside a repo or before the first commit.
			const res = await pi.exec("git", ["diff", "HEAD", "--shortstat"], { cwd: ctx.cwd, timeout: 3000 });
			git = res.code === 0 ? parseShortstat(res.stdout) : null;
		} catch {
			git = null;
		} finally {
			gitAt = Date.now();
			gitBusy = false;
			requestRender();
		}
	}

	async function refreshUsage(force = false) {
		const ctx = ctxRef;
		if (!ctx || usageBusy || (!force && Date.now() - usageAt < USAGE_TTL_MS)) return;
		// Plan limits only exist for the Anthropic subscription login.
		if (ctx.model?.provider !== "anthropic") {
			usage = null;
			return;
		}
		usageBusy = true;
		try {
			const token = await ctx.modelRegistry.getApiKeyForProvider("anthropic");
			if (!token) return;
			const res = await fetch(USAGE_URL, {
				headers: { Authorization: `Bearer ${token}`, "anthropic-beta": "oauth-2025-04-20" },
				signal: AbortSignal.timeout(10_000),
			});
			// Keep the last good numbers on a transient failure rather than blanking the line.
			if (res.ok) usage = (await res.json()) as Usage;
		} catch {
			// Same: a network blip should not clear the display.
		} finally {
			usageAt = Date.now();
			usageBusy = false;
			requestRender();
		}
	}

	function sessionTotals(ctx: ExtensionContext) {
		let tokens = 0;
		let cost = 0;
		for (const e of ctx.sessionManager.getEntries()) {
			const u =
				e.type === "message" && (e.message.role === "assistant" || e.message.role === "toolResult")
					? (e.message as { usage?: any }).usage
					: e.type === "usage" || e.type === "compaction" || e.type === "branch_summary"
						? (e as { usage?: any }).usage
						: undefined;
			if (!u) continue;
			tokens += (u.input ?? 0) + (u.output ?? 0) + (u.cacheRead ?? 0) + (u.cacheWrite ?? 0);
			cost += u.cost?.total ?? 0;
		}
		return { tokens, cost };
	}

	function render(width: number, branch: string | null, statuses: ReadonlyMap<string, string>): string[] {
		const ctx = ctxRef;
		if (!ctx) return [];
		const { tokens, cost } = sessionTotals(ctx);

		const line1 = [c(YELLOW, `Model: ${shortModelName(ctx.model?.name ?? ctx.model?.id ?? "no model")}`), c(GRAY, `Total: ${formatTokens(tokens)}`)];
		line1.push(c(CYAN, `⎇ ${branch ?? "no git"}`));
		line1.push(c(GRAY, git ? `(+${git.ins},-${git.del})` : "(no git)"));

		const line2 = [c(GREEN, `Cost: $${cost.toFixed(2)}`)];
		const now = Date.now();
		if (usage?.five_hour) {
			line2.push(c(BLUE, `5h: ${usage.five_hour.utilization.toFixed(1)}%`));
			line2.push(c(BLUE, `Reset: ${formatDuration(Date.parse(usage.five_hour.resets_at) - now)}`));
		}
		if (usage?.seven_day) {
			line2.push(c(BLUE, `Weekly: ${usage.seven_day.utilization.toFixed(1)}%`));
			line2.push(c(BLUE, `Weekly Reset: ${formatDuration(Date.parse(usage.seven_day.resets_at) - now)}`));
		}

		const cu = ctx.getContextUsage();
		const window = cu?.contextWindow ?? ctx.model?.contextWindow ?? 0;
		const line3 =
			cu && cu.tokens !== null && cu.percent !== null
				? `Context: [${contextBar(cu.percent)}] ${formatTokens(cu.tokens)}/${formatTokens(window)} (${Math.round(cu.percent)}%)`
				: `Context: [${contextBar(0)}] ?/${formatTokens(window)}`;

		const lines = [line1.join(SEP), line2.join(SEP), c(GRAY, line3)];
		// Replacing the footer hides other extensions' setStatus() text (e.g. "ADHD ON"), so re-show it.
		if (statuses.size > 0) {
			lines.push(
				[...statuses.entries()]
					.sort(([a], [b]) => a.localeCompare(b))
					.map(([, text]) => text.replace(/\s+/g, " ").trim())
					.join(" "),
			);
		}
		return lines.map((l) => truncateToWidth(l, width));
	}

	pi.on("session_start", async (_e, ctx) => {
		ctxRef = ctx;
		if (!ctx.hasUI) return;
		ctx.ui.setFooter((tui, _theme, footerData) => {
			requestRender = () => tui.requestRender();
			const unsub = footerData.onBranchChange(() => {
				void refreshGit(true);
				tui.requestRender();
			});
			return {
				dispose() {
					unsub();
					requestRender = () => {};
				},
				invalidate() {},
				render: (width: number) => render(width, footerData.getGitBranch(), footerData.getExtensionStatuses()),
			};
		});
		clearInterval(usageTimer);
		// Also keeps the reset countdowns ticking while idle.
		usageTimer = setInterval(() => void refreshUsage(true), USAGE_TTL_MS);
		void refreshGit(true);
		void refreshUsage(true);
	});

	pi.on("tool_execution_end", async () => void refreshGit());
	pi.on("model_select", async () => void refreshUsage(true));
	pi.on("agent_end", async () => {
		void refreshGit(true);
		void refreshUsage();
	});
	pi.on("session_shutdown", async () => {
		clearInterval(usageTimer);
		usageTimer = undefined;
	});
}
