(defpackage #:pai-v3.mind
  (:use #:cl #:pai-v3.kernel)
  (:export
   ;; relations
   #:relation-tally #:render-relation-tally #:close-ones #:*relation-days*
   ;; tokens
   #:estimate-tokens #:*chars-per-token*
   ;; dialogue
   #:receive-turn #:deliver-reply #:post-notice #:recent-dialogue #:parse-structured-silence
   #:dialogue-row-text #:dialogue-row-tokens #:dialogue-row-event-id
   #:dialogue-row-speaker #:dialogue-row-channel #:dialogue-row-kind
   ;; provider
   #:provider-profile #:make-provider-profile #:complete #:provider-failure
   #:provider-failure-status #:provider-failure-partial
   ;; thoughts
   #:request-thought #:thought-row #:thought-steps #:define-tool #:*tools* #:think
   #:reflecting-p #:tools-for #:tools-in-hand #:tool-index-text #:tool-name #:*agent-defining*
   ;; web
   #:*http-get* #:*fetch-allow-private* #:html-text #:search-experience
   #:beads #:*beads-post* #:coding-agent-message #:coding-agent-for-token
   #:host-folder-request #:*host-files-post*
   #:observed-history #:observed-live #:model-capture #:*capture-hook*
   #:raise-concern #:close-concern #:open-concerns #:concern-row #:quiet-tick #:salience-of
   #:avatar-image-id #:docket-items #:open-work #:transition-work #:reopen-work
   #:carry-add #:carry-revise #:carry-consider-now #:carry-close #:carried-items #:carried-due #:carried-item
   ;; knowledge graph
   #:lineage-hop #:lineage-path #:render-lineage #:form-entity #:admit-fact #:retract-fact #:merge-entities
   #:graph-entity #:find-entities #:entity-facts #:fact-evidence #:graph-health #:graph-refused #:predicate-allows-p
   #:entities-named-in #:search-entities #:render-fact #:graph-search
   #:form-graph #:apply-formation #:formation-messages #:request-graph-formation
   ;; models
   #:profile-for #:*route-signals*
   #:*thought-policy* #:*thought-provider* #:*assemble-thought-context*
   #:*reply-delta-hook* #:interrupt-thought
   ;; persona
   #:render-identity #:*identity-order* #:adopt-trait #:adopt-influence
   #:affect-now #:render-affect #:modulator-drift #:drive-drift #:body-feeling
   #:note-affect-residue #:visible-affect-residue #:render-affect-residue
   #:recent-formation-shifts #:render-recent-formation-shifts
   ;; aims over becoming_lanes (lanes.lisp)
   #:active-aims #:render-aims-slot
   ;; percepts & neuro-symbolic perceptors (percepts.lisp)
   #:define-receptor #:emit-percept #:recent-percepts #:habituated-salience #:percept-token-p
   #:define-perceptor #:register-perceptor #:perceptor-ingest #:perceptor-decision-counts
   ;; current-situation projection (situation.lisp, one-loop stage 2)
   #:make-empty-situation #:situation-fold #:situation-decay
   #:situation-ingest #:situation-tick #:situation-pending
   #:situation-hearers #:situation-mark-taken #:situation-taken-p #:situation-render
   ;; bus lookup (bus.lisp)
   #:bus-publish #:bus-read #:bus-by-observation-id #:world-epoch #:queue-loop-event #:lookup-loop-event #:drop-loop-event
   ;; declarative attention substrate (loop-attention.lisp, one-loop stage 2b)
   #:focus-policy #:make-focus-policy #:focus-policy-name #:register-focus-policy #:define-focus-policy #:find-focus-policy
   #:focus-candidate #:make-focus-candidate #:focus-candidate-id #:focus-candidate-policy-ref
   #:focus-candidate-resume-ref #:focus-candidate-coalesce-key #:focus-candidate-absorbed #:focus-candidate-execute-fn
   #:register-candidate-source #:unregister-candidate-source #:define-candidate-source
   #:collect-focus-candidates #:attention-choose #:attention-absorb-list #:attention-absorb-siblings
   #:record-attention-settled #:attention-last-settled #:attention-reset-settled
   #:record-attention-deferred #:attention-deferred-report
   ;; single System-2 stream (loop-stream.lisp, one-loop stage 3)
   #:stream-focus #:make-stream-focus #:stream-focus-id #:stream-focus-generation #:stream-focus-policy-ref
   #:stream-focus-candidate-id #:stream-focus-resume-ref #:stream-focus-thought-id
   #:stream-focus-state #:stream-focus-priority #:stream-focus-steer-notes
   #:stream-decide #:stream-current #:stream-start #:stream-attach-thought #:stream-note-context-built
   #:stream-steer #:stream-pop-steer-notes #:stream-request-preempt
   #:stream-preempt-pending-p #:stream-ack-preempt #:stream-complete
   #:stream-paused-bookmarks #:stream-mark-bookmark-resumed #:stream-reset
   #:*stream-wake-hook* #:*stream-preempt-check-hook* #:*stream-steer-notes-hook* #:*stream-concluded-hook* #:*stream-context-built-hook*
   ;; situation context + unified hearer-tier gate (loop-context.lisp, one-loop stage 4)
   #:*step-hearer-tier* #:loop-context-enabled-p #:thought-place-name
   #:resolve-step-hearer-tier #:hearer-tier-speech-allowed-p #:effective-recall-audience
   ;; body state (body.lisp)
   #:*places* #:make-body-anchor #:body-at #:body-anchor-of #:body-now #:note-body #:set-body-pose #:body-words
   #:filter-private-wearing #:public-body-state
   ;; semantic spatial map (spatial-map.lisp, bead v3-u6g) & embodied agency (embodied.lisp, v3-uoe)
   #:observe-spatial-landmark #:spatial-landmarks-in #:spatial-known-places
   #:spatial-fact-class-authority
   #:render-facing-view #:render-place-memory #:render-place-recall
   #:embodied-tick
   ;; shared room perception & tools (space.lisp, Phase D / v3-baw.4.5)
   #:peer-audience-p #:room-audience-p #:non-operator-audience-p #:+shared-room-place+ #:+shared-room-audience+
   #:*room-state-fn* #:*room-join-fn* #:*room-leave-fn* #:*room-say-fn*
   #:*room-leave-note-fn* #:*room-read-note-fn* #:*room-take-note-fn* #:*room-interact-fn*
   #:*room-pin-fn* #:*room-unpin-fn* #:*room-examine-pin-fn*
   #:*room-answer-hook* #:*room-gate-status-fn* #:record-room-heard #:apply-room-reflex
   #:room-quiet-p #:room-quiet-log
   #:render-where-i-am #:deliver-room-speech
   ;; the reply check's evidence from the senses (thought.lisp)
   #:register-perceived-now #:perceived-now
   ;; who changed a setting (settings-tools.lisp)
   #:setting-change
   ;; images (images.lisp)
   #:store-image #:image-row #:image-data-url
   #:run-periodic #:*periodic-hooks* #:*quiet-starters* #:request-summaries #:working-summary #:*activity-hook* #:*activity-listeners* #:*progress-hook*
   ;; scenes (scenes.lisp)
   #:request-scene-summaries #:scene-summary-for #:scene-summary-between #:latest-scene-summary #:recent-scene-summaries
   #:add-schedule #:cancel-schedule #:run-due-schedules #:cron-next #:local-slot #:local-to-universal
   ;; context
   #:assemble-context #:define-context-profile #:define-slot-source #:*task-head-notes*
   #:recent-context-manifests
   ;; now-window (v3-j2u.4)
   #:note-now-signal #:now-decayed-salience #:now-visible-signals #:now-window-lines #:now-lane-feeder
   ;; incubation (v3-okh.8)
   #:note-incubation-fragment #:open-incubation-promotions #:incubation-for-lane #:settle-incubation #:run-incubation-pass #:*incubation-synthesizer*
   ;; memory
   #:form-memory #:recall #:recent-memories-near #:withheld-topics #:conversations-elsewhere #:turn-cues-pending #:offer-turns #:encode-vector #:decode-vector
   #:sensitivities-for #:*embedder* #:embed
   ;; grants
   ;; interaction recall
   #:handles-in #:handles-labelled #:experience-mentioning #:experience-near
   #:facts-near #:fact-statement #:live-fact #:entity-names
   #:open-worlds-for #:entity-knowledge #:fact-ended
   #:note-depiction #:note-depictions #:pictures-of #:depicted-in
   #:memory-strength #:memory-origin #:memory-record #:memory-text-local #:define-consolidation #:consolidation-budget-left #:define-embedding-source
   #:nearest-vectors #:unit-vector-octets
   #:define-open-items #:open-items-about #:mentions-any-p #:define-step-note #:local-stamp #:written-ago
   #:grant-topic #:revoke-topic #:granted-class #:authority-refused #:classify-status #:calibrated-chars-per-token))

(in-package #:pai-v3.mind)

(defparameter +shared-room-place+ "commons"
  "The place id representing the shared room.")
