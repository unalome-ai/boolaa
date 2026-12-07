import { expect, test } from "@playwright/test";
import { adminClient, apiUser, deleteUsers, login, serviceRoleKey, throwaway } from "./helpers";

// Settings → Send feedback (docs/boolaa-spec.md, "Send feedback"; 20261207100000_feedback.sql).
const KEY = serviceRoleKey();
const RUN = Date.now().toString(36);
const sender = throwaway("Feedback", RUN);

test.afterAll(async () => {
  if (KEY) await deleteUsers(KEY, [sender.email]);
});

test("Send feedback: pick a kind, write, send; the row is stored with the app details", async ({ page }) => {
  test.skip(!KEY, "needs the service role key");
  test.setTimeout(120_000);
  await apiUser(sender);
  await login(page, sender.email);
  await expect(page).toHaveURL(/\/onboarding/);
  await page.locator("#bubble-name").fill(`E2E feedback ${RUN}`);
  await page.locator('form button[type="submit"]').first().click();
  await expect(page).toHaveURL(/\/home$/);
  await page.keyboard.press("Escape"); // the invite sheet opens after creating a bubble

  await page.goto("/settings");
  const settings = page.locator("main:visible");
  await settings.getByTestId("settings-feedback").click();
  const sheet = page.getByTestId("feedback-sheet");
  await expect(sheet).toBeVisible();
  await expect(sheet.getByTestId("feedback-kind-problem")).toHaveAttribute("aria-pressed", "true");
  await expect(sheet.getByTestId("feedback-send")).toBeDisabled();
  await sheet.getByTestId("feedback-kind-idea").click();
  await expect(sheet.getByTestId("feedback-message")).toHaveAttribute("placeholder", "What would make Boolaa better for you?");
  const text = `Dark mode for the widgets please ${RUN}`;
  await sheet.getByTestId("feedback-message").fill(`  ${text}  `);
  await sheet.getByTestId("feedback-send").click();
  await expect(page.getByTestId("feedback-sheet")).toHaveCount(0);
  await expect(settings.getByTestId("notice")).toHaveText("Thanks! We read every message.");

  const admin = adminClient(KEY!);
  const { data: list } = await admin.auth.admin.listUsers({ perPage: 1000 });
  const user = list.users.find((u) => u.email === sender.email);
  const { data: rows, error } = await admin.from("feedback").select("*").eq("user_id", user!.id);
  expect(error).toBeNull();
  expect(rows).toHaveLength(1);
  expect(rows![0]).toMatchObject({ kind: "idea", message: text, platform: "web", app_version: "web", locale: "en" });
  expect(rows![0].bubble_id).toBeTruthy();
  expect(rows![0].device).toContain("Mozilla");
});
