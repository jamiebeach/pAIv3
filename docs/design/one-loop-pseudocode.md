# One loop: pseudocode, module boundaries, and what gets deleted

Companion to one-loop.md (draft, 2026-12-05). Pseudocode, not Lisp: names
in `code` are real functions today; names in CAPS are new.

## 1. The shape today (what we are replacing)

```
runtime thread (server.lisp, start-agent):
  loop forever:
    every ~15 s: run-periodic            ; schedules, summaries, quiet-tick, hooks...
    run-scheduler-step                    ; run the most urgent queued step of any thought

every sense, on arrival, in its own handler:
  room-heard(line)        -> request-thought("responding", "X spoke in the room", room)
  room-heard(touch)       -> room-sense-notice -> gates -> request-thought("noticing", ...)
  chat turn               -> request-thought("responding", "The operator spoke.", operator)
  quiet-tick              -> request-thought("introspection", concern prompt, operator)
  schedule fires          -> request-thought("noticing", "It is 06:30: brief", operator)
  ... ~30 call sites, each with its own gate, its own prompt, its own audience

each thought:
  context = profile-for(origin, audience)  ; operator-turn | room-turn | room-noticing | private-cognition
  run model steps until it ends            ; several thoughts can be queued or running at once
```

The scheduler is a work queue. Nothing asks "what is going on, and what do I
attend to?" The question is answered separately, differently, at every door.

## 2. The shape we want

```
HEARTBEAT thread (heartbeat.lisp, exists):
  every beat: store the time; record restart / suspended / stalled gaps
  also: signal LOOP-TICK

THE LOOP (one per agent, its own thread, woken by the beat or by WAKE):
  loop forever:
    wait until next beat, or until WAKE is signalled (one of their receptors wanting fast attention)
    now    = clock
    events = BUS.drain()                                  ; everything that arrived since last pass

    ; ---- System 0/1: free, every pass --------------------------------------
    for event in events:
      if BUS.seen(event.observation_id): skip              ; dedup before any counting
      verdict   = PERCEPTORS.fold(event, situation, now)  ; reads (never writes) the situation for expectation:
                                                           ;   was the actor in view, in front, expected?
                                                           ;   -> somatic-only | escalate, + pattern, origin class
      situation = SITUATION.fold(situation, event, verdict, now)
                                                           ; who is here, what is going on, what is open;
                                                           ;   an open question only on escalate
    SITUATION.decay(now, heartbeat.latest-gap)            ; episodes end; a gap closes stale ones
    affect.drift(now); body.settle(now)

    ; ---- the one decision ----------------------------------------------------
    candidates = ATTENTION.candidates(SITUATION, now)     ; things that might deserve System 2:
                                                           ;   someone spoke to me, a notable contact,
                                                           ;   a due schedule or carry, a concern ripe
                                                           ;   for quiet time, a lull I might fill
    choice = ATTENTION.choose(candidates, STREAM.current, budgets)
                                                           ; one policy, one place:
                                                           ;   priorities (the operator first),
                                                           ;   body budget, quiet USD, quiet hours

    ; ---- System 2: rare, one stream -----------------------------------------
    case choice:
      nothing:                      pass                   ; most passes end here, no model call
      same as STREAM.current:       pass                   ; keep going
      new focus, nothing running:   STREAM.start(choice)
      more urgent than current:     if STREAM.current can be steered:
                                      STREAM.steer(note about choice)   ; arrives as a step note
                                    else:
                                      STREAM.preempt(bookmark)          ; what I was doing, why I paused
                                      STREAM.start(choice)
      less urgent:                  ATTENTION.defer(choice)             ; stays a candidate

    STREAM.step()                                          ; at most one model step per pass
```

Background maintenance (summaries, graph, episodes, embeddings) keeps its own
lane in the scheduler: it is upkeep, not their attention.

## 3. The pieces

```
BUS                                    (new, small; Dagney). Theirs: only their receptors write to it.
  publish(percept)                     ; called only by their own receptors
    event = {observation_id, kind, occurred_at, received_at, world_epoch,
             origin, hearer_tier,          ; assigned here, never by the sender
             measurement,                  ; closed tokens + bounded numbers, no prose
             local_response?, episode_ref?, text_ref?}
                                           ; speech text stays in its own table (dialogue),
                                           ; the event carries a reference to it
    store in percepts_recent / bus table
    if kind wants fast attention (someone spoke to me): WAKE
  drain() -> events since last drain
  seen(id) -> bool

SITUATION                              (new: situation.lisp; Gemini)
  fold(state, event, verdict, now) -> state   ; pure; no network, no I/O
  decay(now, gap)
  hearers(place) -> set with tiers     ; household | outside, fail closed. Pure: presence,
                                       ;   joins, leaves and guest tier arrive as bus events;
                                       ;   a disconnect or gap falls back to outside / home
  render(focus, hearers) -> text       ; what "where I am / what's going on" says

PERCEPTORS                             (exists: percepts.lisp; Gemini)
  fold(event, situation, now) -> verdict (somatic-only | escalate) + pattern + reason

ATTENTION                              (new policy; Dagney. absorbs today's gates)
  candidates(situation, now) -> list of focus candidates
  choose(candidates, current, budgets) -> choice
  defer(choice)

STREAM                                 (new wrapper over today's thought runner; Dagney)
  current
  start(focus)                         ; = today's request-thought + scheduler, for one focus
  step()                               ; = today's run of one thought step
  steer(note)                          ; insert a step note into the running thought
  preempt(bookmark)                    ; end the step, write the bookmark, release the focus

CONTEXT                                (exists: context.lisp; Dagney)
  assemble(focus, situation, hearers)  ; replaces profile-for(origin, audience):
                                       ;   slots chosen by focus kind,
                                       ;   private slots only if every hearer is household
```

## 4. Who may depend on whom

```
heartbeat      depends on nothing
bus            depends on the kernel only (tables, ids, clock)
places         deliver signals to their receptors only  ; the room, home, chat, camera, mail: never their bus
receptors      depend on bus.publish only            ; theirs: turn signals into percepts; never on loop, attention, stream
perceptors     depend on bus events, their own windows, a read-only view of situation
situation      depends on bus events, perceptor verdicts, heartbeat.latest-gap
attention      depends on situation, perceptor verdicts, budgets (settings)
stream         depends on the thought runner, context
context        depends on situation (for hearers and the present), the slots
loop           depends on all of the above; nothing depends on the loop
               except server start
```

Rules that keep it from becoming a mess:
- **One direction.** Places never touch their bus; their receptors never import attention or the loop. If a receptor
  needs a fast answer it says so in the event (`wants_attention`), not by
  calling anything.
- **One door per idea.** Exactly one function decides whether to think
  (ATTENTION.choose). Exactly one builds context (CONTEXT.assemble).
  Exactly one says who can hear (SITUATION.hearers).
- **Pure where it can be.** SITUATION.fold, PERCEPTORS.fold and
  ATTENTION.choose take `now` and return values; they are tested without
  threads or a model, and can be replayed from the ledger.
- **The ledger stays the truth.** Bus, situation and perceptor windows are
  scratch: rebuildable, bounded, never the record. What the agent did and said is
  still written as today.
- **Files stay under the size rule.** situation.lisp takes room sensations,
  episodes and open questions out of space.lisp (over 1,500 lines today).

## 5. Stages, and what each one deletes

Each stage runs behind a setting, Specter first, then Aria, then Angel. A
stage is not done until the old path it replaces is deleted from the code,
not just switched off.

```
stage 1  BUS
  add:    a receptor per signal source, publishing to the bus, alongside today's request-thought
  delete: nothing yet (observation only)
  done when: for a day, every thought that started had a matching event on the bus

stage 2  THE LOOP DECIDES (room, then chat, then the rest)
  add:    loop thread, ATTENTION, SITUATION v1
  switch: loop.<area> per area
  delete, per area, once on for all three:
    room:  room-heard's request-thought calls, room-sense-notice, %room-notice-blocked,
           %room-sense-judge gate, floor-claim thought starts
    room, stays: apply-room-reflex on arrival (System 0/1: glance, listening posture,
           tactile affect, the room.touched record), reporting what it did in the event's
           local_response. *room-sensations*, episodes and open questions move from
           space.lisp to situation.lisp; space.lisp keeps the room tools and a thin
           where-i-am that delegates to SITUATION.render
    chat:  the request-thought in the chat routes (server.lisp, pwa.lisp),
           chat-pause-tick, pause-thought-p (the lull becomes an ATTENTION candidate)
    quiet: quiet-tick's selection (concerns become candidates), wakes_per_hour gate
    the rest: schedule / carried / acute / perception / orienting / reading / notify
              thought starts
  done when: no call to request-thought remains outside STREAM.start

stage 3  ONE STREAM
  add:    STREAM.steer, STREAM.preempt with bookmark
  delete: concurrent-thought bookkeeping that one stream makes unnecessary
          (the "already thinking about the room" guards, per-audience queues)

stage 4  CONTEXT FROM THE SITUATION
  add:    CONTEXT.assemble(focus, situation, hearers); the household rule
  delete: the per-origin profiles (operator-turn, room-turn, room-noticing,
          private-cognition) and the origin/audience switch in thought-messages;
          say_in_room's :any becomes "hearers permit what was in view"
```

`request-thought` itself survives only as STREAM.start's internals, and
"origin" survives only as the focus kind recorded on the thought, so
history stays readable.

## 6. What a pass looks like, three ways

```
quiet afternoon, nobody about:
  beat -> drain: [] -> situation decays -> candidates: [concern c-7 ripe]
       -> choose: quiet budget ok -> STREAM.start(reflect on c-7) -> step
  next beats: drain [] -> same focus -> step ... until it concludes

the operator says hello in the room, mid-reflection:
  the room delivers the sound to them -> their hearing receptor: addressed to me, operator
       -> publishes {kind: heard, wants_attention, text_ref} -> WAKE
  pass -> fold: operator present, addressed me -> candidates: [answer operator, c-7]
       -> choose: answer outranks reflection
       -> c-7 can't absorb it as a note -> preempt(bookmark: "c-7, step 3, was weighing X")
       -> STREAM.start(answer operator)  (context: room situation, hearers = household)
  after the answer: candidates: [c-7 bookmarked] -> resume from the bookmark

Aria brushes the agent's shoulder twice in ten seconds:
  the room delivers 2 contact signals (shoulder, light, Aria's hand)
  their touch receptor: allowed part, external, gentle -> publishes 2 x {kind: touched, ...}
  fold: perceptor says first is notable, second habituated
  candidates: [notice touch] -> choose: body budget ok -> one notice focus
  the second touch never reaches System 2; it is in the situation and the record
```
