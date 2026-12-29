# Synthetics Desk

## Start chatting on a prepared Mac

Double-click **SyntheticsDesk.app** and choose **Connect**. Pick an employee,
type a message and choose **Send**. Leave the conversation open in front to see replies.

The first time, choose **Set Up…** instead. Desk finds your employees, shows what it will change and
connects after you choose **Set Up**. There is no code to type and nothing to run in Terminal. You need
Synthetics with at least one employee; see the engine's
[Desk guide](https://github.com/noteling/synthetic/blob/main/docs/desk-setup.md).

You connect once. After that Desk reopens into Chat, also the next day. You choose **Connect**
again only after **Disconnect**, after 30 days without using Desk, or when setup added or removed
an employee. Desk never reconnects by itself after one of these. Builds without a Developer ID
signature also need it after each app update. The Desk service has to be running: if it isn't,
Desk says it's waiting and opens Chat when it answers.

## Install

For macOS 14 or later (Apple silicon or Intel). No Swift or Xcode needed
to run the app.

1. Download **SyntheticsDesk.dmg** from [Releases](https://github.com/noteling/synthetics-desk/releases)
   and double-click it. If there's no app download yet, ask your admin
   for a build. The source code archives aren't apps.
2. Drag **SyntheticsDesk.app** to Applications and double-click it.
3. A release is notarized by Apple and opens without a warning. If macOS says it can't check the
   app or that it's damaged, stop and ask whoever gave it to you.

Choose **Try sample** to explore offline.

**Build from source** (developers or IT with Swift 6 on macOS):
run `./build-app.sh` from the checkout. It creates `.build/SyntheticsDesk.app`
and `.build/SyntheticsDesk.zip`, checking the plist, both architectures,
signature and sample data on the build Mac without opening a window.
Use `./check-app.sh /path/to/SyntheticsDesk.app` to repeat the check.
Pass a release version explicitly with `./build-app.sh 0.1.0`. To sign with
your own identity instead of ad hoc, add it and its team ID:
`./build-app.sh 0.1.0 IDENTITY TEAMID`, and `./check-app.sh APP TEAMID`.

`./build-dmg.sh .build/SyntheticsDesk.app SyntheticsDesk.dmg` puts the app in a dmg with an
Applications link and checks what's inside. For a release, first have Apple notarize the zip and
staple the app, then add `IDENTITY TEAMID PROFILE` (PROFILE is your `notarytool` keychain profile):
the dmg is then signed, notarized and stapled too.

## What Desk does

A desktop app for the person who works with Synthetics employees
([noteling/synthetic](https://github.com/noteling/synthetic)).

The goal: one window that shows what your employees need from you, and lets you talk to them:

- **Needs you**: questions waiting for your answer. Read them in Admin, answer them in Chat.
- **Worth noticing**: finished goals, results and reports.
- **Blockers**: work that is stuck, on whom, and since when.
- **You could**: suggestions from your employees, with yes or no.
- **Chat**: talk with each employee, with history. When someone isn't running or has reached today's
  limit, a button under their name fixes it after you confirm. It needs a service that offers this.
- **Settings**: change your company's own settings files in a form, for example which sites an
  employee may use. It only appears when your desk service has tabs registered.

Messages can come from any source. The app is one more channel under the Synthetics
channel contract, so a team's own Slack, email or other connector keeps working
next to it, and the goal is to show your direct conversations whichever connector carried them.

## Run the inbox

On macOS 14 or later with Swift 6 and Swift Testing (recent Xcode or
Command Line Tools), run from this checkout:

```sh
swift build
./test.sh
swift run SyntheticsDesk
```

Use `./test.sh`, not plain `swift test`: standalone Command Line Tools may
need its extra Swift Testing framework search paths.

Choose **Try sample → Admin → Worth noticing → Explore sample tags** for a separate
[read-only example](TAGGING.md) of notices and optional questions.

Choose **Try sample → Admin → Blockers → Explore more sample blockers** to filter
a separate [read-only snapshot](BLOCKERS.md) by recipient or scheduled wake.
The paired inbox offers the same filters directly under Blockers when
waits are listed. Refreshing the snapshot resets them. Unknown wait starts
are never inferred from update times.

To connect, choose **Set Up…** once on this Mac, later **Connect**. The app opens **Chat**
directly. Choose **Admin** to load the inbox, including tracked questions. In Admin, if it says
**Inbox unavailable**, check the service and choose **Refresh** without connecting again.

**How Set Up works.** Desk looks in `~/Library/LaunchAgents` for the employees' own launch agents. They say which
Python, Synthetics folder and employees' folder to use. An agent counts only if the file and its folder belong to
you and nobody else can write to them. Desk runs `synthetics desk plan` with them and shows the answer; if there is
more than one Synthetics, or more than one owner, it asks which. The button then runs `synthetics desk apply` for exactly
that plan, and Desk connects. If anything changed in between, nothing is done and you see the new plan. If Desk gets
no answer, it says that it doesn't know the result; choose **Check Again** to see what is left. Later, choose
**Set Up Again…** in the ••• menu after adding or removing employees, to turn approvals on or off, or to restart the
service. When the plan ends your login, it says so before you choose. An employee's session is refused, but
Desk can't tell who clicks.

**How Connect works.** Setup writes `connect.json` in `~/Library/Application Support/org.noteling.SyntheticsDesk`.
It says where the installed command is and holds no secret. Desk uses it only if the file and its folder
belong to you and nobody else can write to them. Connect runs that command once and reads a one-time
code from its pipe. The code lasts 30 seconds, goes straight to the service on 127.0.0.1 and is never
shown, saved or logged. The command refuses inside an employee session.

Choose **Refresh** to update it; on a temporary outage
the last successful snapshot stays visible with a warning instead of current counts.
Admin shows a **Needs you** count only when the server confirms a successful
read and the count matches the listed questions. Suggestions don’t count.
Older servers can still list questions without confirming the count.
If some reads fail, the other available questions stay visible. A rejected read (4xx) or
malformed snapshot clears the inbox.

**Saved connection.** Desk keeps the session cookie and port in one item,
“Synthetics Desk connection”, in your login Keychain, never in a file,
preference, argument or log. The same item holds the names and IDs of up to 100
people, so the list shows at once when you reopen Desk. They can't be clicked until
your desk confirms them, so someone removed while Desk was closed is shown by name
until then. No messages, questions or status are saved. The names go when you
disconnect, when the session ends, and when your desk refuses the people list. macOS lets only this app's signing identity
read it without asking, and Desk never opens a password dialog for it.
Builds signed by the same Developer ID team share the item, so an update
stays connected. An ad-hoc build is its own identity: its next build can't
read or remove the item, so choose **Disconnect** before updating, then
**Connect** with the new app. **Disconnect** deletes the item, or blanks its
contents if an earlier build created it and macOS refuses the deletion,
then asks the engine to end that session. If the engine is
unreachable, the forgotten session ends there after 30 days unused. The engine’s
`answer-desk logout-all` ends every session at once. An engine without
renewable sessions ends them after 12 hours. When a session has ended,
Desk says so, removes the saved login and waits for you to choose **Connect**. If the engine
only can't check the session right now, Desk keeps it and tries again.

The app follows no redirects and trusts this Mac and its accounts: whoever can use
your unlocked Mac account can open Desk as you. That includes an employee that controls your
screen: Desk can't tell who clicks. On reopening, Desk sends the
cookie to the saved port on 127.0.0.1 and can't verify which program is
listening there. Don't use it on a Mac shared with people you don't trust.

Without an engine, choose **Try sample** for a bundled synthetic snapshot. Choose **Admin** and try typing an answer under
**Needs you** or choosing **Yes** or **No** under **You could**. These
are local sample replies, not approvals. Nothing leaves the window or
survives quitting. An unknown wait start is shown as unknown, not inferred
from a work update.

Tests run offline with simulated responses and the r1 fixture and check the
[Desk API](https://github.com/noteling/synthetic/blob/main/docs/answer-desk.md#native-desk-v1)
payload and receipt handling. A receipt means received, not processed.
In **Needs you**, Admin and Chat show the full wrapped question when the
inbox supplies it. Older servers may send only a shortened title. For a
read-only question, check the employee’s chat for the original message or
ask them for the details. A chat reply doesn’t formally answer the question
or remove its card.

**Answering in Chat.** A question for you appears as a **Needs you** card at
the top of that employee's chat. If there are several, the arrows on the card
go through them. When your engine allows
[answering on the card](https://github.com/noteling/synthetic/blob/main/docs/answer-desk.md),
write in the card's own box and choose **Send reply**. If the card asks you to
do something, it also has **Done**; a note is optional. Either button closes
the request: the card goes away once the answer is saved, and Desk shows
**Sent to** with the employee's name. To ask something first, use the message
box at the bottom of the chat. That leaves the card open.
If Desk can't tell whether an answer arrived, the card keeps your text and
offers **Try again**, which can't send it twice. If the request was already
answered or withdrawn, Desk says so, and what you wrote isn't sent.
A card without these buttons says where to reply instead.

**Approving in Chat.** When an employee asks to do something that needs your
yes, its card has **Approve** and **Decline**. Approve asks for Touch ID or your
Mac password; that prompt names the employee and the action, and it is what you
allow, once. If the request changed, expired or was answered in the meantime,
nothing is approved and Desk says so. Without the buttons, approvals are turned
off or your Synthetics is older: see
[the setup guide](https://github.com/noteling/synthetic/blob/main/docs/desk-setup.md#approvals).
Touch ID stops an employee that only controls the screen, not a program that
runs under your own Mac account.

**Reviewing a question.** Some engines offer a separate review step instead.
When available, choose **Review question** to read the full current
question in a separate sheet. Scroll the question without losing the answer
controls. Type your answer and choose **Send answer**. An accepted receipt
confirms storage only. Choose **Close and refresh** to return to the inbox.
If a question is unavailable during review or submission (404 or 409 not_open),
Desk drops that snapshot and refreshes automatically. This does not prove
the question is closed: a read-only server can list a title without
allowing access to its details. Refreshing after that refusal
closes the editor; it does not confirm your answer.
If that reload fails, refresh manually or connect again after expiry.
Suggestions use the same review step before Yes/No. An approval is never given
in this review step.
Finish or close one question before opening another or refreshing. If a
receipt is uncertain, **Retry identical answer** resends the original bytes
only on request. Discarding the retry does not recall a sent answer.
Quitting or session expiry still loses local drafts and retries. For read-only chat,
choose **Try sample**. Chat opens on Fern’s direct messages. Choose
**Show older messages** to see email, Slack and Desk together in time order.
Select Ash for an empty chat.
Switch to **Admin** for the four lists; Chat retains the loaded conversation.
The composer is disabled in this read-only view. This uses
[synthetic direct history](CHAT.md) only.

Paired chat requires an engine with [direct chat](CHAT.md) enabled. If
unavailable, choose **Admin** to keep using the inbox. Select an employee,
type up to 8192 UTF-8 bytes, then **Send** or press Return.
Shift-Return adds a line. Start a line with `1. ` or `- ` and Return
continues the list; Return on an empty item ends it. ⌘Return always sends,
also from a list or code block. Select text and use
⌘B or ⌘I for bold or italic. Markdown stays visible while writing;
messages display formatting. Use backticks for code or triple backticks
on separate lines for blocks. “Is typing…” means the employee has
started on your message; “Waiting for” means it hasn’t been picked up yet.
A message is not a tracked answer. Stored means accepted, not read.
Send again while a message is pending to queue more in order. Accepted
messages clear automatically. If a message fails, only later messages to the
same person wait; everyone else's still go out. The reason and your choices
are under the message:

- **Not sent:** choose **Edit** to put it back in the message box or
  **Delete** to drop it. **Try again** also appears if Desk couldn't reach
  the service.
- **Not sure this arrived:** choose **Try again**, which can't send it twice,
  or **Hide**. Hide only removes it from this screen; it doesn't recall a
  message that arrived, and writing it again may duplicate it.
- **Waiting for the message above:** after you delete, hide or edit the failed
  one, the next message is held until you choose **Send**. If you edited the
  failed message, sending the new copy lets the rest go out too.

Disconnecting or session expiry clears unsent messages.
Drafts and retries live only in memory for this pairing. The active employee’s
chat refreshes every two seconds in foreground; changes can reset
pagination. **Refresh** in Chat reloads employees and keeps the one you chose.

The employee you click is selected at once; their messages follow. Chats you
already opened show immediately and refresh behind that. You can choose
someone else while a message is still being sent: it keeps its recipient.
Each employee’s status is the last one Desk read. Older than a minute, it
fades and says how old it is. “?” means Desk is still checking or can’t read
that employee’s status; the line at the top of the chat says which.

License: Apache-2.0.
