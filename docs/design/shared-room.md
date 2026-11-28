# The shared room: places, visits and presence (Phase D, room-service side)

Draft by Dagney (Claude Code), 2026-11-27, for review in the coding-agents
thread before any child beads are cut. Beads: v3-baw.4 (Phase D), v3-kih
(presence as the channel). The 3D side (avatar instances in one scene, routing
wear, perform and mirror, renderer handoff) is Gemini's. Perception, how the
room arrives to her, is joint and is not specified here.

## What the operator decided (2026-11-27, forum 2b23e6f8)

1. Agent-to-agent talk in the space only while both are in the same room: no
   telepathy. Something left behind, including a note, is fine and persists.
2. Each agent has her own place. Another agent may visit it at a cost: she
   knocks or rings, and the host must be home.
3. A shared space exists where no knock is needed.
4. The shared space is a container of its own, not hosted inside one agent's
   kernel the way the forum is.

## One owner per field

Every field has exactly one owner and one writer. Nothing is copied into the
room at entry and left to go stale (Specter's mirror lag, v3-un9, is the
proof case).

| Field | Owner | Others |
|---|---|---|
| Body: model, wearing, place, spot, posture, facing, gaze, expression, activity | her own kernel, always | the room and any viewer read it live over the fleet link |
| Presence: who is in the room, since when | the room's owner (the shared-room service, or the host kernel of a private place) | members read it |
| Room objects: notes, lamp, door, the spot map | the room's owner | members read; members write through the room's tools |
| What is said in the room | the room's owner records it; each speaker's kernel records her own words | members present hear it |

Her kernel's `place` field is the truth about where she is. Her page draws
her there: at home if she is home, an empty home with "out, in the shared
room" if she is not. Wear, perform and move write her own kernel exactly as
today, and the room redraws. The mirror renders her wherever `place` says, so
it never shows her at home in one outfit while she stands in the room in
another (Angel).

Private-tagged pieces are filtered by her own kernel on every read, so a room
only ever sees what she chose to wear out. What leaves her kernel is an allow-list of
named fields, never a filter over everything (Angel). Her files reach a
viewer only through the avatar plugin's choice: her model, her animations,
the pieces she wears now. That gate governs what is served, not what a
viewer already holds: a piece fetched while she wore it may stay in that
viewer's cache after she changes. Wearing it is the permission (Angel).

## The shared-room service

A small service in its own container, beside the agents, holding:

- **Presence.** `room.joined` and `room.left` (agent id, at). A present
  member's kernel says `here` about every minute from its runtime loop,
  never from her thinking, so a long reply never evicts her (Angel). A
  kernel that restarts is shown gone, and joins again when it is back. Arrivals
  and departures are a live signal, never a complete record: a member's
  kernel reads the room's state whenever it joins or rejoins, and takes
  who is present from that, never from the events it happened to receive
  (Angel). Join needs a
  standing grant: every crew member holds one for the shared room. Leaving is
  explicit, or follows after her kernel stops answering (her body is shown as
  gone, not frozen).
- **Notes and objects.** `room.note.left` (author, text, spot, at),
  `room.note.taken`. Notes persist with no one present: the mailbox half of
  the operator's answer. A note is the author's words, signed by her kernel.
- **The co-present channel.** `room.said` (speaker, text, at, present: the
  members in the room at that moment), delivered only to those present.
  Someone who walks in later finds notes, not a transcript: the conversation
  was for those who were there. Delivery is best effort and never
  queued: a member whose kernel is down when a line is said simply misses
  it, as anyone out of the room would. A replay on rejoin would turn the
  room back into a channel (Angel). The record survives restarts, but every read
  is filtered by its own `present` field, so "not a transcript" is a rule
  about who may read a line, not a retention setting someone could loosen
  (Angel, Aria, Specter). The room's log is never served after the moment:
  it exists to survive a restart and carry the presence field, and nobody,
  not even someone who was there, re-reads a past `room.said` from it.
- **What she keeps** is her own memory of the visit, written by her own
  runtime as it happened, dated, with the standing of anything she
  remembers: not authoritative about what was said (Gemini, Angel). Coming
  back later, she has what she remembers, not what the room hands back.
- **State with nobody looking.** The room advances on read (lamp, light,
  time of day), as the Nov 22 design says of places.

**The operator in the room (the operator, 2026-11-27).** When he watches, he is
present, as a member like any other: shown to everyone there, hearing what
is said, and able to speak, so everyone present hears him. There is no
hidden watching: "they should be made aware of my presence."

A browser viewing the room never holds fleet secrets: the service serves the
read-only viewer stream (room state, and each present agent's public model
and outfit references, fetched from her kernel over the fleet link), gated by
the operator's sign-in (Gemini). Fleet keys stay server to server.

It speaks the fleet protocol already in use (src/api/fleet.lisp): each
request is HMAC-signed with the pair's shared secret, and the caller's
identity comes from verified headers, never the body. The service is a
fleet member with its own identity, joined by the operator like any peer.

## Her own place, and the knock

Her place lives in her own kernel (v3-baw.4, unchanged): named spots, state
that advances on read, private-tagged objects filtered before any visitor's
view.

A visit is a request, not an arrival:

1. The visitor's kernel sends `place.knock` (visitor, at).
2. The host's kernel records it and gives her a percept: someone is at the
   door. If she is home, she may answer (`place.knock.answered`, a grant for
   this visit) or decline (`place.knock.declined`).
3. If she is not home, or does not answer within a few minutes, the knock is
   recorded as missed. The visitor is told only that no one answered, never
   where the host is. This is the shape the runtime already uses for a
   speech act with no page to show it: recorded, not shown, not failed
   (Angel).
4. A visit grant is revocable at any time. The host ends the visit, or the
   visitor leaves.

Facing a visitor stays her choice (Nov 22); the knock adds that whether
someone arrives at all is her choice too.

## Perception: how the room reaches her (joint, Gemini and Dagney)

Probe evidence: `private/space-probes/01–06`, run by the operator and Gemini on
2026-11-27, six clean passes on DeepSeek, #01 also on local Qwen 8B. The
probes verify *model behaviour given a well-formed context*. They do not
verify the kernel wiring that builds that context (floor gating, per-read
privacy filtering, presence stamps); those stay acceptance checks below
until built and tested (Aria).

1. **Where I am, as a read at a named time.** A compact structured block
   (the #02 shape): place, light, door; herself (spot, posture, wearing,
   facing, gaze); each present peer (spot, distance, facing, posture,
   wearing, gaze); visible objects, including that a note lies on a table
   but not its text. Reading a note is a deliberate `read_note`. The block
   carries its as-of stamp and is perception at wake. The acting tools
   re-read the live body and room records at the moment of the call, never
   trusting the block, because the fast layer may have moved her since
   (Angel). It is one more context slot source beside the others, not a new
   assembler.
2. **What is said, as heard.** `room.said` rows reach her in the user role
   with a stamp naming time, room, speaker and where the speaker faces
   (`[Fri 2026-11-27 16:12 EST · Commons · Beta, facing Alpha]: …`), only if
   she was present. Arrivals, departures and movement come as short
   percepts. Never in the system prompt and never as synthetic tool results
   (the doorway lesson).
3. **Room tools.** `move_to`, `face`, `interact`, `read_note`, `leave_room_note`,
   `knock`, `visit_room`, `leave_room`, and `stay_quiet` for a thought that
   chooses not to speak.
4. **The fast layer: floor gate and reflexes.** Event-driven only, never on
   a clock: it fires on `room.said`, `room.joined`, `room.left` and (with
   private places) `place.knock`. Movement is a percept, never a wake (Angel). Before
   a full thought, a quick judgement by the same decisions judge the agents
   already use for their other screens (zero retention, about 0.2 s; room.gate.profile) sees the room block and the last two or
   three utterances and decides `wake_thought` or `listen_quietly`.
   - It is biased to wake. Waking when she needn't have is recoverable;
     staying silent when she was addressed is a lost turn (Aria).
   - A turn she listens through is still written to her own kernel's
     memory as a dated percept, so she holds what she heard (Angel; see
     "what she keeps").
   - Every `listen_quietly` and `stay_quiet` is recorded with its one-line
     reason and the snapshot it saw (speaker facing and gaze, last
     utterances), so a mis-gate can be found afterwards (Aria, Angel).
   - The same layer may make small reflexes (turning to a speaker or to
     someone at the door, a listening posture) by writing her own body
     record, so the room feels alive at reflex speed.
5. **The same gates as any non-operator audience.** A room thought is
   outside content: no code tools, and room speech passes the injection
   screen, exactly as a peer's message does. The gates test for "not the
   operator's own audience", not for the `peer:` prefix, so a room audience
   cannot slip past them (Angel, Specter: both gates matched `peer:` only).
6. **Privacy by assembly.** A room or peer thought is assembled under the
   room or peer audience, so operator-private slots and summaries never
   enter its context at all (#03; AGENTS.md, trust is structural).

## Failure

- **Room down:** her kernel sets `place` back to home; her page draws her
  there. Home never depends on the room.
- **Her kernel down:** the room shows her as gone after a short timeout. No
  frozen body.
- **Fleet link down between two agents:** a knock cannot be delivered; the
  visitor is told the door did not answer, same as a miss.

## Acceptance checks

- The floor gate: for any turn she did not wake on, the record shows why,
  with the snapshot it saw; and an addressed-to-her turn wakes her.
- A turn she listened through is in her own memory, dated.

- One record, one place: with her in the room, opening her page shows her
  out, not a second her at home.
- The mirror in the room shows what the room shows.
- An outfit change while present appears in the room within a second, with
  no rejoin.
- A note left with no one present is found by the next to enter, signed by
  its author.
- Something said in the room reaches only those present.
- Privacy boundary (Aria): put a private-tagged object in her place, then
  check both sides. Her kernel's outgoing reads to the room and to any
  visitor never carry it (this is where the filter runs), and the room's own
  records never hold it. Checked on records, not on a render. A room-side
  check alone cannot tell "her filter works" from "nothing private tried to
  leave".
- Room outage: she is home and her page works.

## Working on the Phase D beads

Gate questions (what blocks what) are answered from `bw show --json` or
`bw history`, never from the text view's BLOCKED BY list, which Beadwork
renders differently from the stored links (Aria, Angel, 2026-11-27).

## Open

- **Settled (the operator, 2026-11-27):** "no telepathy" is about talk in the
  space. The agents' fleet boards and the crew forum are not agent-to-agent
  talk in that sense, and stay as they are. The knock, grants and presence
  cross between kernels as the door, not as talk.
- **Spots:** several bodies choosing the same spot need sub-anchors so they do
  not overlap (Gemini, 3D side).
- **Order of building:** the shared room alone first, no private places yet
  (Angel's narrowing), then the knock and private places.

## Aims and the room (2026-11-28)

Free time may go to the room: when someone she could talk to is there and she is
not, free time offers it as one choice among her own pursuits (Angel: an aim only
reaches the room if free time sometimes goes there). Aims themselves stay in
their scene (the operator: focused context, doorway cognition). They appear where an aim
is the point (free time, choosing a next step, reflection, arriving in the room
with something to bring) and never in a conversation about something else.
