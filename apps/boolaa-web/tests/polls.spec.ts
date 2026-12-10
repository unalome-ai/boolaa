import AxeBuilder from "@axe-core/playwright";
import { expect, test, type Locator, type Page } from "@playwright/test";
import {
  addVote,
  nextChoice,
  pollDraftReady,
  pollResults,
  removeVote,
  replaceMyVotes,
  withOptionText,
  type Poll,
  type PollVote,
} from "../src/lib/polls";
import { apiUser, deleteUsers, login, selectBubble, serviceRoleKey, throwaway } from "./helpers";

// Polls in chat (docs/boolaa-spec.md "Polls", migration 20261210100000_chat_polls.sql). Two throwaway
// members in one throwaway bubble: Ana creates and closes, Ben votes; both watch it live.

const RUN = Date.now().toString(36);
const ANA = throwaway("PollAna", RUN);
const BEN = throwaway("PollBen", RUN);

test.afterAll(async () => {
  const key = serviceRoleKey();
  if (key) await deleteUsers(key, [ANA.email, BEN.email]);
});

test("helpers: choices, shares of distinct voters, hidden voters, merge by id, composer rules", () => {
  const poll: Poll = {
    id: "p",
    message_id: "m",
    creator_id: "u1",
    question: "Q",
    multiple: true,
    closed_at: null,
    options: [
      { id: "b", position: 1, text: "B" },
      { id: "a", position: 0, text: "A" },
      { id: "c", position: 2, text: "C" },
    ],
  };
  const v = (id: string, option: string, user: string, pollId = "p"): PollVote => ({ id, poll_id: pollId, option_id: option, user_id: user });
  let votes = [v("1", "a", "u1"), v("2", "b", "u1"), v("3", "a", "u2"), v("4", "a", "u3"), v("5", "a", "u9", "other")];
  const r = pollResults(poll, votes, "u1");
  expect(r.voters).toBe(3);
  expect(r.options.map((o) => [o.option.id, o.count, o.percent, o.mine])).toEqual([
    ["a", 3, 100, true],
    ["b", 1, 33, true],
    ["c", 0, 0, false],
  ]);
  expect(pollResults(poll, votes, "u1", new Set(["u2", "u3"])).options[0]).toMatchObject({ count: 1, percent: 100, userIds: ["u1"] });
  expect(pollResults(poll, [], "u1").options.every((o) => o.percent === 0)).toBe(true);

  expect(nextChoice(false, new Set(), "a")).toEqual(["a"]);
  expect(nextChoice(false, new Set(["a"]), "b")).toEqual(["b"]); // switch
  expect(nextChoice(false, new Set(["a"]), "a")).toEqual([]); // take it back
  expect(nextChoice(true, new Set(["a"]), "b").sort()).toEqual(["a", "b"]);
  expect(nextChoice(true, new Set(["a", "b"]), "a")).toEqual(["b"]);

  expect(addVote(votes, votes[0]!)).toBe(votes); // the echo of our own vote changes nothing
  expect(removeVote(votes, "nope")).toBe(votes); // another bubble's delete
  votes = replaceMyVotes(votes, "p", "u1", [v("9", "c", "u1")]);
  expect(votes.filter((x) => x.user_id === "u1").map((x) => x.id)).toEqual(["9"]);

  expect(pollDraftReady("Q", ["a", ""])).toBe(false);
  expect(pollDraftReady("  ", ["a", "b"])).toBe(false);
  expect(pollDraftReady("Q", ["Pizza", " pizza "])).toBe(false); // duplicates, case-insensitive
  expect(pollDraftReady("Q", ["Pizza", "Sushi", ""])).toBe(true);
  expect(withOptionText(["", ""], 1, "x")).toEqual(["", "x", ""]);
  expect(withOptionText(["", "", ""], 0, "x")).toEqual(["x", "", ""]);
  expect(withOptionText(Array(10).fill("o"), 9, "x")).toHaveLength(10);
});

/** axe (WCAG 2.2 A/AA, serious and critical) over one part of the page, like tests/a11y.spec.ts. */
async function scan(page: Page, where: string, include: string) {
  await page.waitForTimeout(700); // entrance animations settle first
  const result = await new AxeBuilder({ page }).withTags(["wcag2a", "wcag2aa", "wcag21a", "wcag21aa", "wcag22aa"]).include(include).analyze();
  const bad = result.violations.filter((v) => v.impact === "serious" || v.impact === "critical");
  expect.soft(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(" ")).join(", ")}`), where).toEqual([]);
}

const nav = (page: Page, key: string) => page.getByTestId("sidebar").getByTestId(`nav-${key}`).click();
const card = (page: Page, question: string) => page.getByTestId("chat-poll-card").filter({ hasText: question });
const option = (c: Locator, text: string) => c.getByTestId("poll-option").filter({ hasText: text });

test("create, vote live, switch, multiple answers, Votes sheet, close, delete", async ({ browser }) => {
  test.setTimeout(180_000);
  test.skip(!serviceRoleKey(), "needs the local service-role key");

  const ana = await apiUser(ANA);
  const ben = await apiUser(BEN);
  const { data: bubble, error } = await ana.sb.rpc("create_bubble", { p_name: `Polls ${RUN}` });
  expect(error).toBeNull();
  const { data: req } = await ben.sb.rpc("request_to_join", { p_invite_code: bubble!.invite_code });
  expect((await ana.sb.rpc("approve_join_request", { p_request_id: req!.id })).data).toBe(true);

  const anaCtx = await browser.newContext();
  const benCtx = await browser.newContext();
  const anaPage = await anaCtx.newPage();
  const benPage = await benCtx.newPage();
  await login(anaPage, ANA.email);
  await login(benPage, BEN.email);
  await selectBubble(anaPage, bubble!.name);
  await selectBubble(benPage, bubble!.name);
  await nav(anaPage, "chat");
  await nav(benPage, "chat");
  await expect(anaPage.getByTestId("chat-status")).toHaveAttribute("data-live", "true");
  await expect(benPage.getByTestId("chat-status")).toHaveAttribute("data-live", "true");

  // --- Create: two fields to start, a third appears, duplicates don't count, × removes a field.
  const q1 = `Pizza or sushi ${RUN}?`;
  await anaPage.getByTestId("chat-poll").click();
  const sheet = anaPage.getByTestId("poll-sheet");
  await expect(sheet).toBeVisible();
  await expect(sheet.getByTestId("poll-question")).toHaveAttribute("placeholder", "Ask something…");
  await expect(sheet.getByTestId("poll-option-1")).toHaveAttribute("placeholder", "Option 1");
  await expect(sheet.getByTestId("poll-option-3")).toHaveCount(0);
  await expect(sheet.getByTestId("poll-option-remove-1")).toHaveCount(0);
  await expect(sheet.getByTestId("poll-send")).toBeDisabled();
  await scan(anaPage, "new poll sheet", "[role=dialog]");
  await sheet.getByTestId("poll-question").fill(q1);
  await sheet.getByTestId("poll-option-1").fill("Pizza");
  await sheet.getByTestId("poll-option-2").fill(" pizza ");
  await expect(sheet.getByTestId("poll-option-3")).toBeVisible();
  await expect(sheet.getByTestId("poll-send")).toBeDisabled(); // two options, but the same one
  await sheet.getByTestId("poll-option-2").fill("Sushi");
  await sheet.getByTestId("poll-option-3").fill("Soup");
  await expect(sheet.getByTestId("poll-option-4")).toBeVisible();
  await sheet.getByTestId("poll-option-remove-3").click();
  await expect(sheet.getByTestId("poll-option-3")).toHaveValue("");
  await expect(sheet.getByTestId("poll-multiple")).toHaveAttribute("aria-checked", "false");
  await expect(sheet.getByTestId("poll-send")).toBeEnabled();
  await sheet.getByTestId("poll-send").click();
  await expect(anaPage.getByTestId("poll-sheet")).toHaveCount(0);

  const anaCard = card(anaPage, q1);
  const benCard = card(benPage, q1);
  await expect(anaCard).toBeVisible();
  await expect(benCard).toBeVisible(); // live
  await expect(anaCard.getByTestId("poll-option")).toHaveText([/Pizza/, /Sushi/]);
  await expect(anaCard.getByTestId("poll-label")).toHaveText("Poll");
  await expect(anaCard.getByTestId("poll-summary")).toHaveText("No votes yet");
  await expect(benCard.getByTestId("poll-option-vote").first()).toHaveAttribute("role", "radio");

  // --- Ben votes Pizza, then switches to Sushi; Ana sees both live.
  await option(benCard, "Pizza").getByTestId("poll-option-vote").click();
  await expect(option(benCard, "Pizza")).toHaveAttribute("data-selected", "true");
  await expect(option(benCard, "Pizza").getByTestId("poll-option-vote")).toHaveAttribute("aria-label", "Pizza, 1 vote, 100 percent, Selected");
  await expect(option(anaCard, "Pizza")).toHaveAttribute("data-count", "1");
  await expect(option(anaCard, "Pizza")).toHaveAttribute("data-selected", "false");
  await expect(anaCard.getByTestId("poll-summary")).toHaveText("1 vote");
  await expect(anaCard.getByTestId("poll-summary")).toHaveAttribute("aria-label", "1 vote, Show who voted");

  await option(benCard, "Sushi").getByTestId("poll-option-vote").click();
  await expect(option(benCard, "Sushi")).toHaveAttribute("data-selected", "true");
  await expect(option(benCard, "Pizza")).toHaveAttribute("data-selected", "false");
  await expect(option(anaCard, "Sushi")).toHaveAttribute("data-count", "1");
  await expect(option(anaCard, "Pizza")).toHaveAttribute("data-count", "0");
  await expect(anaCard.getByTestId("poll-summary")).toHaveText("1 vote");

  // Ana votes Pizza: 2 voters, 50 % each.
  await option(anaCard, "Pizza").getByTestId("poll-option-vote").click();
  await expect(anaCard.getByTestId("poll-summary")).toHaveText("2 votes");
  await expect(benCard.getByTestId("poll-summary")).toHaveText("2 votes");
  await expect(option(benCard, "Pizza").getByTestId("poll-option-vote")).toHaveAttribute("aria-label", "Pizza, 1 vote, 50 percent");

  // --- Votes sheet: names and avatars per option, yours as "You".
  await anaCard.getByTestId("poll-summary").click();
  const votes = anaPage.getByTestId("poll-votes-sheet");
  await expect(votes).toBeVisible();
  await expect(votes.getByTestId("poll-votes-option").filter({ hasText: "Pizza" }).getByTestId("poll-voter-name")).toHaveText(["You"]);
  await expect(votes.getByTestId("poll-votes-option").filter({ hasText: "Sushi" }).getByTestId("poll-voter-name")).toHaveText([BEN.name]);
  await anaPage.keyboard.press("Escape");
  await expect(votes).toHaveCount(0);
  // The option's count opens it too (Ben's view).
  await option(benCard, "Pizza").getByTestId("poll-option-count").click();
  await expect(benPage.getByTestId("poll-votes-sheet").getByTestId("poll-votes-option").filter({ hasText: "Pizza" }).getByTestId("poll-voter-name")).toHaveText([ANA.name]);
  await benPage.keyboard.press("Escape");

  // --- Multiple answers: each tap toggles one option.
  const q2 = `Which days ${RUN}?`;
  await anaPage.getByTestId("chat-poll").click();
  await sheet.getByTestId("poll-question").fill(q2);
  await sheet.getByTestId("poll-option-1").fill("Monday");
  await sheet.getByTestId("poll-option-2").fill("Tuesday");
  await sheet.getByTestId("poll-option-3").fill("Friday");
  await sheet.getByTestId("poll-multiple").click();
  await expect(sheet.getByTestId("poll-multiple")).toHaveAttribute("aria-checked", "true");
  await sheet.getByTestId("poll-send").click();
  const benMulti = card(benPage, q2);
  const anaMulti = card(anaPage, q2);
  await expect(benMulti).toBeVisible();
  await expect(benMulti.getByTestId("poll-label")).toHaveText("Poll · Multiple answers");
  await expect(benMulti.getByTestId("poll-option-vote").first()).toHaveAttribute("role", "checkbox");
  await option(benMulti, "Monday").getByTestId("poll-option-vote").click();
  await option(benMulti, "Friday").getByTestId("poll-option-vote").click();
  await expect(option(benMulti, "Monday")).toHaveAttribute("data-selected", "true");
  await expect(option(benMulti, "Friday")).toHaveAttribute("data-selected", "true");
  await expect(option(anaMulti, "Monday")).toHaveAttribute("data-count", "1");
  await expect(option(anaMulti, "Friday")).toHaveAttribute("data-count", "1");
  await expect(anaMulti.getByTestId("poll-summary")).toHaveText("1 vote"); // one voter
  await option(benMulti, "Monday").getByTestId("poll-option-vote").click();
  await expect(option(benMulti, "Monday")).toHaveAttribute("data-selected", "false");
  await expect(option(benMulti, "Friday")).toHaveAttribute("data-selected", "true");
  await expect(option(anaMulti, "Monday")).toHaveAttribute("data-count", "0");
  await expect(option(anaMulti, "Friday")).toHaveAttribute("data-count", "1");
  const pollId2 = await anaMulti.getAttribute("data-poll-id");
  const { data: stored } = await ben.sb.from("poll_votes").select("option_id").eq("poll_id", pollId2!).eq("user_id", ben.id);
  expect(stored).toHaveLength(1);
  // Both looks of the card (mine and someone else's) pass axe.
  await scan(anaPage, "poll cards (creator)", "[data-testid=chat-list]");
  await scan(benPage, "poll cards (voter)", "[data-testid=chat-list]");

  // --- Home card: the newest message is a poll, shown with 📊.
  await nav(anaPage, "home");
  await expect(anaPage.locator("main:visible").getByText(`📊 ${q2}`)).toBeVisible();
  // Search shows it the same way.
  await anaPage.getByTestId("search-button").click();
  await anaPage.getByTestId("search-input").fill(`days ${RUN}`);
  const hit = anaPage.getByTestId("search-hit").filter({ hasText: q2 });
  await expect(hit.getByTestId("search-poll")).toHaveText("📊 ");
  await anaPage.keyboard.press("Escape");
  await nav(anaPage, "chat");

  // --- Close: only the creator has it; after closing, no more votes.
  await expect(benPage.getByTestId("chat-message").filter({ has: benCard }).getByTestId("chat-poll-close")).toHaveCount(0);
  const anaMsg = anaPage.getByTestId("chat-message").filter({ has: anaCard });
  await anaMsg.getByTestId("chat-poll-close").click();
  await anaPage.getByTestId("poll-close-confirm").click();
  await expect(anaCard).toHaveAttribute("data-closed", "true");
  await expect(anaMsg.getByTestId("chat-poll-close")).toHaveCount(0);
  await expect(benCard).toHaveAttribute("data-closed", "true"); // live
  await expect(benCard.getByTestId("poll-label")).toHaveText("Poll · Closed");
  await expect(benCard.getByTestId("poll-closed")).toBeVisible();
  await expect(option(benCard, "Pizza").getByTestId("poll-option-vote")).toBeDisabled();
  await expect(option(benCard, "Sushi")).toHaveAttribute("data-count", "1"); // results stay
  const pollId1 = await benCard.getAttribute("data-poll-id");
  const refused = await ben.sb.rpc("vote_poll", { p_poll_id: pollId1!, p_option_ids: [] });
  expect(refused.error?.message).toContain("poll closed");

  // --- Delete: the poll becomes the usual placeholder for both, and its rows are gone.
  await anaMsg.getByTestId("chat-delete").click();
  await anaPage.getByTestId("chat-delete-confirm").click();
  await expect(anaCard).toHaveCount(0);
  await expect(benCard).toHaveCount(0);
  await expect(benPage.getByTestId("chat-deleted")).toHaveCount(1);
  const { data: gone } = await ben.sb.from("polls").select("id").eq("id", pollId1!);
  expect(gone).toEqual([]);

  await anaCtx.close();
  await benCtx.close();
});
