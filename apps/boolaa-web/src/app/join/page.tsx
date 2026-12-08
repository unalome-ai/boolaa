import { redirect } from "next/navigation";

/** A bare /join (an invite link that lost its code) goes to the start page instead of a 404. */
export default function Page() {
  redirect("/");
}
