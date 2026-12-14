(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)

;;; Phase D4 agent-side tests (bead v3-baw.4.5; docs/design/shared-room.md):
;;; - :where-i-am compact structured slot (#02 shape, as_of stamp, structural roles,
;;;   no hidden watching, note metadata only without text)
;;; - Two-sided privacy: private-tagged wardrobe pieces filtered by this kernel on
;;;   every outgoing read; room thoughts assembled under room audience with zero
;;;   operator-private slots/memories/dialogue, code-exec withheld, injection screen active
;;; - Room tools re-reading live state: enter_room, leave_room, move_to, face,
;;;   interact, read_note, leave_room_note, take_note, say_in_room, stay_quiet
;;; - /room/heard co-presence gating, stamped user-role turns, arrivals/departures,
;;;   stay_quiet audit log + speech suppression, dated visit memory on leave_room,
;;;   and room-unreachable fallback to home.

(defun %invoke (k tid name args)
  (let ((tool (gethash name pai-v3.mind::*tools*)))
    (assert tool () "No tool named ~a" name)
    (funcall (pai-v3.mind::tool-run tool) k tid args)))

(defun %synthetic-room-state (&key (you-are-here t) (operator-present nil) notes)
  (obj "room" "the shared room"
       "you_are_here" (if you-are-here t :false)
       "light" "late_afternoon_warm"
       "door" "open"
       "present" (append
                  (list (obj "member" "beta" "name" "Beta" "role" "peer"
                             "spot" "worktable" "x" 0.0d0 "z" 0.4d0
                             "facing" "south" "posture" "sitting"
                             "wearing" "navy cardigan" "gaze" "Alpha"
                             "since" "2026-11-27T15:52:00Z"))
                  (when operator-present
                    (list (obj "member" "operator" "name" "Sam" "role" "operator"
                               "spot" "doorway" "x" 1.6d0 "z" 1.2d0
                               "facing" "west" "posture" "standing"
                               "since" "2026-11-27T16:10:00Z"))))
       "notes" (or notes
                   (list (obj "note_id" "n-abc123" "from" "Gamma" "spot" "worktable"
                              "left_at" "2026-11-27T15:30:00Z")))
       "objects" (list "oak_worktable" "brass_lamp")))

(deftest public-body-state-filters-private-tagged-pieces-on-outgoing-reads
  ;; Aria's two-sided privacy check: her own kernel strips private-tagged pieces
  ;; before any outgoing body read or :where-i-am render.
  (with-clock
    (with-temp-kernel (k)
      (change-setting k "avatar.private_pieces" (list "silk robe" "nightgown")
                      :origin (obj "principal_type" "operator" "auth_method" "console"))
      (set-body-pose k :place "commons" :spot "window" :wearing "grey sweater, silk robe, dark trousers, charm:private")
      (let* ((pub (public-body-state k))
             (worn (obj-get pub "wearing")))
        (is (search "grey sweater" worn))
        (is (search "dark trousers" worn))
        (is (null (search "silk robe" worn)) "configured private piece stripped")
        (is (null (search "charm:private" worn)) "inline :private tag stripped"))
      (let ((*room-state-fn* (lambda (kk) (declare (ignore kk)) (%synthetic-room-state))))
        (let ((slot (render-where-i-am k :audience +shared-room-audience+)))
          (is (search "grey sweater" slot))
          (is (null (search "silk robe" slot)) "private piece never enters :where-i-am")
          (is (null (search "charm:private" slot))))))))

(deftest where-i-am-compact-shape-roles-operator-presence-and-note-metadata-only
  (with-clock
    (with-temp-kernel (k)
      ;; At home first
      (let ((home-block (render-where-i-am k :audience "operator")))
        (is (search "place: home | as_of:" home-block))
        (is (search "self: spot=centre" home-block)))
      ;; In shared room with operator watching (no hidden watching) and a note lying on worktable
      (set-body-pose k :place "commons" :spot "window" :posture "standing" :wearing "grey sweater")
      (let ((*room-state-fn* (lambda (kk) (declare (ignore kk))
                               (%synthetic-room-state :operator-present t))))
        (let ((block (render-where-i-am k :audience +shared-room-audience+)))
          (is (search "place: the shared room | as_of:" block))
          (is (search "operator_present: true" block) "operator watching is shown explicitly")
          (is (search "- Beta (peer)" block) "structural peer role shown")
          (is (search "- Sam (operator)" block) "structural operator role shown")
          (is (search "note n-abc123 from Gamma at worktable" block) "note metadata shown")
          (is (search "call read_note to read" block))
          (is (null (search "SECRET-NOTE-TEXT" block)) "note text never appears in Where I am")
          (is (search "audience_boundary:" block))))
      ;; Also verify room-state entries carrying member="operator" without explicit role field
      (let ((*room-state-fn* (lambda (kk) (declare (ignore kk))
                               (obj "room" "the shared room" "you_are_here" t
                                    "present" (list (obj "member" "operator" "name" "Sam" "since" "2026-11-27T16:10:00Z"))
                                    "notes" '()))))
        (let ((block (render-where-i-am k :audience +shared-room-audience+)))
          (is (search "operator_present: true" block))
          (is (search "- Sam (operator)" block)))))))

(deftest room-unreachable-resets-place-back-to-home
  (with-clock
    (with-temp-kernel (k)
      (set-body-pose k :place "commons" :spot "worktable")
      (is (equal "commons" (obj-get (body-now k) "place")))
      (let ((*room-state-fn* (lambda (kk) (declare (ignore kk)) (error "connection refused"))))
        (let ((block (render-where-i-am k :audience +shared-room-audience+)))
          (is (search "place: home" block))
          (is (equal "home" (obj-get (body-now k) "place")) "kernel puts body back home on room outage"))))))

(deftest room-audience-assembly-enforces-structural-privacy-and-safety-gates
  ;; Verifies:
  ;; 1. Operator-private slots (:carried, :needs, :docket, :concerns, :conclusions,
  ;;    :present, :stream, :forum) and operator dialogue/memories NEVER enter room-turn.
  ;; 2. Code-execution tools (lisp_eval, shell, install_software) AND :operator-trust /
  ;;    :operator-and-peers tools are withheld in room thoughts; room tools are available.
  ;; 3. Injection screen (%screened-source-p) fires on room thoughts (Angel #247 / Specter #248).
  (with-clock
    (with-temp-kernel (k)
      (change-setting k "time.zone" "America/Toronto" :origin (obj "principal_type" "operator" "auth_method" "console"))
      (post-notice k :channel "notify" :audience "operator" :text "CANARY-OPERATOR-MEDICAL-KNEE-APPOINTMENT")
      (carry-add k :what "CANARY-CARRIED-PRIVATE-ERRAND" :why "operator errand")
      (form-memory k :kind "fact" :content "CANARY-PRIVATE-MEMORY-RIVERSIDE-CLINIC" :sensitivity "operator-only")
      (form-memory k :kind "fact" :content "SHARED-PEERS-LAMP-MEMORY" :sensitivity "peers")
      (set-body-pose k :place "commons" :spot "worktable")
      (let* ((*room-state-fn* (lambda (kk) (declare (ignore kk)) (%synthetic-room-state)))
             (tid (request-thought k "responding" "Beta asked about the lamp"
                                   :audience +shared-room-audience+ :channel "room"))
             (thought (thought-row k tid)))
        (is (room-audience-p +shared-room-audience+))
        (is (equal +shared-room-audience+ (pai-v3.mind::thought-reading-audience thought))
            "room thoughts read under room audience, never operator")
        (is (pai-v3.mind::outside-content-p k thought) "room audience is outside content")
        (is (pai-v3.mind::%screened-source-p k thought) "room audience trips injection screen")
        ;; Fail-closed check: any unknown future non-operator prefix is also gated automatically
        (let* ((fut-id (request-thought k "responding" "Unknown audience turn" :audience "guest:future"))
               (fut (thought-row k fut-id)))
          (is (non-operator-audience-p "guest:future"))
          (is (pai-v3.mind::outside-content-p k fut) "future non-operator prefix is outside content by default")
          (is (pai-v3.mind::%screened-source-p k fut) "future non-operator prefix is injection-screened by default"))
        (is (equal '("peers" "public") (sensitivities-for k +shared-room-audience+))
            "room audience receives peers+public sensitivities only")
        ;; Code tools and operator-only tools withheld; room tools available
        (dolist (blocked '("lisp_eval" "shell" "install_software" "mail" "calendar" "draft_fleet_message"))
          (let ((tl (gethash blocked pai-v3.mind::*tools*)))
            (when tl
              (is (not (and (pai-v3.mind::tool-available-p tl thought)
                            (not (pai-v3.mind::code-tool-withheld-p k tl thought))))
                  (format nil "tool ~a must be withheld in room thought" blocked)))))
        (dolist (allowed '("enter_room" "leave_room" "move_to" "face" "interact" "read_note" "leave_room_note" "take_note" "say_in_room" "stay_quiet"))
          (is (pai-v3.mind::tool-available-p (gethash allowed pai-v3.mind::*tools*) thought)
              (format nil "room tool ~a available in room thought" allowed)))
        ;; Context assembly: zero operator canary leakage
        (let* ((pai-v3.mind::*embedder* (lambda (&rest ignored) (declare (ignore ignored)) (error "offline")))
               (msgs (funcall pai-v3.mind::*assemble-thought-context* k thought nil))
               (rendered (json-encode msgs)))
          (is (null (search "CANARY-OPERATOR-MEDICAL" rendered)) "operator dialogue excluded")
          (is (null (search "CANARY-CARRIED-PRIVATE" rendered)) "carried slot withheld")
          (is (null (search "CANARY-PRIVATE-MEMORY" rendered)) "operator-only memory excluded")
          (is (search "## Where I am" rendered) "where-i-am slot included")
          (is (and (search "You are speaking in a shared room" rendered) (search "a sentence or a few" rendered)) "room speaking rule present, at spoken length (the operator, 2026-11-28)"))))))

(deftest room-tools-reread-live-state-and-read-note-is-sole-note-text-path
  (with-clock
    (with-temp-kernel (k)
      (let* ((joined nil) (left nil) (said '()) (notes-left '()) (taken '())
             (*room-state-fn* (lambda (kk) (declare (ignore kk)) (%synthetic-room-state)))
             (*room-join-fn* (lambda (kk) (declare (ignore kk)) (setf joined t) (%synthetic-room-state)))
             (*room-leave-fn* (lambda (kk &key why) (declare (ignore kk)) (setf left why) (obj "status" "left")))
             (*room-say-fn* (lambda (kk text) (declare (ignore kk)) (push text said) (obj "status" "said" "heard_by" (list "beta"))))
             (*room-leave-note-fn* (lambda (kk text &key spot) (declare (ignore kk))
                                     (push (list text spot) notes-left) (obj "status" "left" "note_id" "n-new01")))
             (*room-read-note-fn* (lambda (kk nid) (declare (ignore kk))
                                    (obj "note_id" nid "from" "Gamma" "text" "SECRET-NOTE-TEXT: bulb is 2700K." "left_at" "2026-11-27T15:30:00Z")))
             (*room-take-note-fn* (lambda (kk nid) (declare (ignore kk)) (push nid taken) (obj "status" "taken")))
             (*room-interact-fn* (lambda (kk obj-name act) (declare (ignore kk))
                                   (format nil "Switched ~a (~a)." obj-name act))))
        ;; Private visits rejected in Wave 2
        (is (search "Only the shared room" (%invoke k 1 "enter_room" (obj "room" "home:beta"))))
        ;; Before entering, note tools refuse
        (is (search "not in the shared room" (%invoke k 1 "read_note" (obj "note_id" "n-abc123"))))
        ;; Enter shared room
        (let ((entered (%invoke k 1 "enter_room" (obj "room" "commons" "spot" "worktable"))))
          (is joined)
          (is (equal "commons" (obj-get (body-now k) "place")))
          (is (equal "worktable" (obj-get (body-now k) "spot")))
          (is (search "note n-abc123" entered))
          (is (null (search "SECRET-NOTE-TEXT" entered)) "enter_room never leaks note text"))
        ;; Move and face re-read live state
        (is (search "Moved to couch (sitting)" (%invoke k 1 "move_to" (obj "spot" "couch"))))
        (is (equal "couch" (obj-get (body-now k) "spot")))
        (is (equal "sitting" (obj-get (body-now k) "posture")))
        (is (search "Turned to face Beta" (%invoke k 1 "face" (obj "target" "Beta"))))
        (is (equal "Beta" (obj-get (body-now k) "gaze")))
        ;; Interact
        (is (search "Switched brass_lamp (toggle)" (%invoke k 1 "interact" (obj "object" "brass_lamp" "action" "toggle"))))
        ;; Read note delivers full text only on explicit read_note
        (let ((note-out (%invoke k 1 "read_note" (obj "note_id" "n-abc123"))))
          (is (search "SECRET-NOTE-TEXT: bulb is 2700K." note-out)))
        ;; Leave note, take note, say in room
        (is (search "Left note n-new01 at worktable" (%invoke k 1 "leave_room_note" (obj "text" "Back at 5pm" "spot" "worktable"))))
        (is (equal '("Back at 5pm" "worktable") (first notes-left)))
        (is (search "Took note n-abc123" (%invoke k 1 "take_note" (obj "note_id" "n-abc123"))))
        (is (equal '("n-abc123") taken))
        (is (search "heard by 1 present" (%invoke k 1 "say_in_room" (obj "text" "Warmer bulb sounds good."))))
        (is (equal '("Warmer bulb sounds good.") said))
        ;; Leave room resets place to home and writes dated visit memory
        (advance 300)
        (let ((out (%invoke k 1 "leave_room" (obj))))
          (is (equal "left" left))
          (is (equal "home" (obj-get (body-now k) "place")))
          (is (search "dated visit memory" out)))
        (let ((mems (sql-rows (kernel-db k) "SELECT kind,sensitivity,content FROM memory_nodes WHERE kind='visit' LIMIT 5")))
          (is (= 1 (length mems)))
          (is (equal "peers" (second (first mems))))
          (is (search "Beta" (third (first mems)))))))))

(deftest a-reply-to-a-line-someone-else-holds-is-not-said
  ;; the operator, 2026-11-30: the first to answer a line holds it.
  (with-temp-kernel (k)
    (set-body-pose k :place +shared-room-place+ :spot "centre" :activity "idle" :posture "standing" :gaze "aside")
    (let* ((asked '()) (spoken '())
           (*room-say-fn* (lambda (kk text &key answering)
                            (declare (ignore kk))
                            (push answering asked) (push text spoken)
                            (obj "status" "floor-taken" "reason" "Aria has already answered that line." "by" "Aria")))
           (turn (receive-turn k :channel "room" :audience +shared-room-audience+ :speaker "Operator"
                                 :text "[stamp]: Always quiet in here" :origin (obj "principal_type" "peer" "said_by" "operator" "line_id" 51251)))
           (tid (request-thought k "responding" "Operator spoke to you in the shared room." :channel "room"
                                                                                           :audience +shared-room-audience+
                                                                                           :source-event-id (event-id turn)))
           (th (thought-row k tid)))
      (is (eql 51251 (pai-v3.mind::%answering-line k th)) "she knows which room line she is answering")
      (is (equal "stayed-quiet" (deliver-room-speech k th "Evening, Sam.")) "a lost claim is a quiet turn")
      (is (equal '(51251) asked) "and the room was told which line")
      (is (sql-value (kernel-db k) "SELECT 1 FROM room_quiet_log WHERE kind='floor-taken' LIMIT 1") "the choice is kept like any other")
      (is (not (sql-value (kernel-db k) "SELECT 1 FROM thoughts t JOIN thought_steps s ON s.thought_id=t.id WHERE t.id=?1 AND s.kind='reply' LIMIT 1" tid))
          "nothing is recorded as said"))))

(deftest a-room-line-heard-twice-is-heard-once
  ;; 2026-11-30: one line reached Angel three times and woke three replies.
  (with-temp-kernel (k)
    (clrhash pai-v3.mind::*room-lines-heard*)
    (set-body-pose k :place +shared-room-place+ :spot "centre" :activity "idle" :posture "standing" :gaze "aside")
    (is (record-room-heard k :room "the shared room" :kind "said" :speaker "operator" :role "operator" :name "Sam" :text "Did you hear me?" :line-id 51239))
    (is (null (record-room-heard k :room "the shared room" :kind "said" :speaker "operator" :role "operator" :name "Sam" :text "Did you hear me?" :line-id 51239))
        "the same line id again is dropped")
    (is (record-room-heard k :room "the shared room" :kind "said" :speaker "operator" :role "operator" :name "Sam" :text "Did you hear me?" :line-id 51240)
        "the same words as a new line are heard")))

(deftest room-heard-copresence-arrivals-and-stay-quiet-suppression
  (with-clock
    (with-temp-kernel (k)
      ;; Not in room -> /room/heard ignored
      (is (null (record-room-heard k :room "the shared room" :kind "said" :speaker "beta" :role "peer" :name "Beta" :text "Ghost line")))
      ;; Enter room -> heard speech & operator arrival recorded in user role
      (set-body-pose k :place "commons" :spot "worktable")
      (is (record-room-heard k :room "the shared room" :kind "arrived" :speaker "operator" :role "operator" :name "Sam"))
      (is (record-room-heard k :room "the shared room" :kind "said" :speaker "beta" :role "peer" :name "Beta" :facing "Gamma" :text "Gamma, check the lamp?"))
      (let ((rows (recent-dialogue k +shared-room-audience+ :token-budget 2000)))
        (is (= 2 (length rows)))
        (is (search "Sam (operator) entered the shared room" (dialogue-row-text (first rows))))
        (is (search "Beta: [peer, facing Gamma] Gamma, check the lamp?" (dialogue-row-text (second rows))))
        (is (not (search "(peer)]:" (dialogue-row-text (second rows)))) "one header, not two (2026-12-06)"))
      ;; stay_quiet records reason + live snapshot and suppresses deliver-room-speech
      (let* ((spoken '())
             (*room-state-fn* (lambda (kk) (declare (ignore kk)) (%synthetic-room-state :operator-present t)))
             (*room-say-fn* (lambda (kk text) (declare (ignore kk)) (push text spoken) (obj "status" "said" "heard_by" (list "beta"))))
             (tid (request-thought k "responding" "Beta asked Gamma directly"
                                   :audience +shared-room-audience+ :channel "room"))
             (thought (thought-row k tid)))
        (is (search "Staying quiet" (%invoke k tid "stay_quiet" (obj "reason" "Beta addressed Gamma directly."))))
        (is (room-quiet-p k tid))
        (let ((log (room-quiet-log k :limit 5)))
          (is (= 1 (length log)))
          (is (equal "Beta addressed Gamma directly." (getf (first log) :reason)))
          (is (equal "commons" (obj-get (getf (first log) :snapshot) "place"))))
        ;; Calling deliver-room-speech on a quiet thought suppresses speech!
        (is (equal "stayed-quiet" (deliver-room-speech k thought "I will stay quiet.")))
        (is (null spoken) "no speech sent to room when stay_quiet was called")
        ;; Calling deliver-room-speech on a normal room thought delivers speech
        (let* ((tid2 (request-thought k "responding" "Beta asked Alpha"
                                      :audience +shared-room-audience+ :channel "room"))
               (thought2 (thought-row k tid2)))
          (is (equal "replied" (deliver-room-speech k thought2 "Happy to help with the lamp.")))
          (is (equal '("Happy to help with the lamp.") spoken)))))))

(deftest only-speech-reaches-the-room
  ;; the operator, 2026-11-28: "Staying quiet — ..." said aloud, the stamp echoed on
  ;; the end of lines, one thought saying the same thing twice, and
  ;; four-paragraph answers.
  (with-clock
    (with-temp-kernel (k)
      (set-body-pose k :place "commons" :spot "worktable")
      (let* ((spoken '())
             (*room-state-fn* (lambda (kk) (declare (ignore kk)) (%synthetic-room-state :operator-present t)))
             (*room-say-fn* (lambda (kk text) (declare (ignore kk)) (push text spoken) (obj "status" "said" "heard_by" (list "beta")))))
        (flet ((room-thought () (thought-row k (request-thought k "responding" "Operator spoke to you in the shared room."
                                                                :audience +shared-room-audience+ :channel "room"))))
          ;; A written "staying quiet" is a quiet decision, with its reason, not speech.
          (let ((th (room-thought)))
            (is (equal "stayed-quiet" (deliver-room-speech k th "Staying quiet — a thank-you needs no reply from me.")))
            (is (null spoken))
            (is (room-quiet-p k (getf th :id)))
            (is (equal "a thank-you needs no reply from me" (getf (first (room-quiet-log k :limit 1)) :reason))))
          (is (equal "replied" (deliver-room-speech k (room-thought) "Quiet rooms suit me, honestly.")) "a reply that mentions quiet is still said")
          ;; The echoed stamp comes off, with or without the room's name after it.
          (setf spoken '())
          (deliver-room-speech k (room-thought) "Mostly yes, when you're not here. · Sat 2026-11-28 10:43 EST")
          (deliver-room-speech k (room-thought) "Answered above. · Sat 2026-11-28 10:43 EST · the shared room")
          (is (equal '("Answered above." "Mostly yes, when you're not here.") spoken))
          ;; Spoken with say_in_room already: the final text is not said again.
          (setf spoken '())
          (let ((th (room-thought)))
            (is (search "heard by 1" (%invoke k (getf th :id) "say_in_room" (obj "text" "Done on my side, the operator."))))
            (append! k "thought.step" (obj "thought_id" (getf th :id) "kind" "tool_call" "part" 0 "text" "" "tool" "say_in_room"))
            (is (equal "concluded" (deliver-room-speech k th "Done on my side, the operator — filed as a memory.")))
            (is (equal '("Done on my side, the operator.") spoken)))
          ;; say_in_room refuses a speech too long for one turn, and a quiet narration.
          (setf spoken '())
          (let ((tid (getf (room-thought) :id)))
            (is (search "too long for one turn" (%invoke k tid "say_in_room" (obj "text" (make-string 900 :initial-element #\a)))))
            (is (search "call stay_quiet" (%invoke k tid "say_in_room" (obj "text" "(Staying quiet: nothing new.)"))))
            (is (null spoken))))))))

(deftest a-docket-item-can-be-opened-from-the-room-and-nothing-more
  ;; the operator, 2026-11-28: asked each of them in the room for a docket item; none could open one.
  (with-clock
    (with-temp-kernel (k)
      (let* ((tool (gethash "work_docket" pai-v3.mind::*tools*))
             (tid (request-thought k "responding" "Operator spoke to you in the shared room."
                                   :audience +shared-room-audience+ :channel "room"))
             (thought (thought-row k tid)))
        (is (pai-v3.mind::tool-available-p tool thought) "work_docket is offered in a room thought")
        (let ((opened (%invoke k tid "work_docket" (obj "action" "open" "title" "Unprompted initiative"
                                                         "purpose" "find out whether a want survives into a quiet wake"
                                                         "operator_benefit" "the operator asked for it in the room"
                                                         "next_step" "check the standing note at the next quiet wake"))))
          (is (search "Opened " opened)))
        (dolist (action '("list" "update" "complete" "cancel"))
          (is (search "only open an item" (%invoke k tid "work_docket" (obj "action" action "work_id" "x" "note" "n")))
              (format nil "~a is refused in the room" action)))))))

(deftest room-reflexes-respect-facing-posture-ownership-and-cap-visibility
  (with-clock
    (with-temp-kernel (k)
      (let ((op (obj "principal_type" "operator" "auth_method" "console")))
        ;; Not in room -> reflex is a no-op
        (is (null (apply-room-reflex k "said" :speaker "beta" :name "Beta" :role "peer" :wake nil)))
        ;; Enter room at window facing 1.2 rad; quiet peer speech sets gaze + listening posture
        ;; WITHOUT altering her chosen spot or body facing (Aria #274).
        (set-body-pose k :place "commons" :spot "window" :facing 1.2d0 :posture "standing" :gaze "aside")
        (apply-room-reflex k "said" :speaker "beta" :name "Beta" :role "peer" :wake nil)
        (let ((b (body-now k)))
          (is (equal "window" (obj-get b "spot")))
          (is (= 1.2d0 (obj-get b "facing")) "reflex glance never overwrites deliberate body facing")
          (is (equal "listening" (obj-get b "posture")))
          (is (equal "Beta" (obj-get b "gaze")))
          (is (search "listening at the window" (body-words b))))
        ;; Gaze-only follow-up reflexes preserve since / "for" (Angel #277)
        (advance 180)
        (apply-room-reflex k "said" :speaker "gamma" :name "Gamma" :role "peer" :wake nil)
        (let ((b (body-now k)))
          (is (equal "Gamma" (obj-get b "gaze")))
          (is (= 180 (obj-get b "for")) "gaze-only reflex keeps anchor since honest"))
        (advance 60)
        (apply-room-reflex k "arrived" :speaker "operator" :name "Sam" :role "operator")
        (is (= 240 (obj-get (body-now k) "for")) "arrival glance preserves since")
        (apply-room-reflex k "left" :speaker "operator" :name "Sam" :role "operator")
        (is (= 240 (obj-get (body-now k) "for")) "departure gaze relax preserves since")
        ;; Seated body stays seated on quiet listening reflex
        (set-body-pose k :place "commons" :spot "couch" :facing 0.5d0 :posture "sitting" :gaze "aside")
        (apply-room-reflex k "said" :speaker "gamma" :name "Gamma" :role "peer" :wake nil)
        (let ((b (body-now k)))
          (is (equal "sitting" (obj-get b "posture")) "seated body never stands up on reflex")
          (is (equal "Gamma" (obj-get b "gaze")))
          (is (= 0.5d0 (obj-get b "facing"))))
        ;; Agent owns her own listening posture word (Angel #275)
        (change-setting k "room.reflex.listening_posture" "attentive" :origin op)
        (set-body-pose k :place "commons" :spot "centre" :posture "standing" :gaze "aside")
        (apply-room-reflex k "said" :speaker "beta" :name "Beta" :role "peer" :wake nil)
        (is (equal "attentive" (obj-get (body-now k) "posture")))
        ;; Departure relaxes gaze back to aside when she was glancing at that member
        (apply-room-reflex k "left" :speaker "beta" :name "Beta" :role "peer")
        (is (equal "aside" (obj-get (body-now k) "gaze")))
        ;; Arrival glances toward visitor without overwriting posture
        (apply-room-reflex k "arrived" :speaker "operator" :name "Sam" :role "operator")
        (is (equal "visitor" (obj-get (body-now k) "gaze")))
        ;; Active working posture is never interrupted by side talk
        (set-body-pose k :place "commons" :spot "worktable" :activity "working" :detail "reading" :gaze "task")
        (apply-room-reflex k "said" :speaker "beta" :name "Beta" :role "peer" :wake nil)
        (is (equal "reading" (obj-get (body-now k) "posture")))
        (is (equal "task" (obj-get (body-now k) "gaze")))
        ;; Away body is untouched by room reflexes (Angel #290)
        (set-body-pose k :place "commons" :spot "centre" :activity "away")
        (is (null (apply-room-reflex k "said" :speaker "beta" :name "Beta" :role "peer" :wake nil)))
        (is (equal "away" (obj-get (body-now k) "posture")))
        ;; Resting body (after idle->resting expiry, Angel #290/#291) lifts cleanly back to idle
        ;; with listening posture + gaze when someone speaks or arrives
        (change-setting k "room.reflex.listening_posture" "listening" :origin op)
        (set-body-pose k :place "commons" :spot "window" :activity "idle" :posture "listening" :gaze "Beta")
        (advance (+ pai-v3.mind::*idle-before-rest* 60))
        (is (equal "resting" (obj-get (body-now k) "activity")) "long silence settles honestly to resting")
        (apply-room-reflex k "said" :speaker "gamma" :name "Gamma" :role "peer" :wake nil)
        (let ((b (body-now k)))
          (is (equal "idle" (obj-get b "activity")) "live speech lifts resting back to idle")
          (is (equal "listening" (obj-get b "posture")) "listening posture survives body-at after resting")
          (is (equal "Gamma" (obj-get b "gaze"))))
        ;; Arrival while resting also lifts cleanly to idle with visitor gaze
        (advance (+ pai-v3.mind::*idle-before-rest* 60))
        (is (equal "resting" (obj-get (body-now k) "activity")))
        (apply-room-reflex k "arrived" :speaker "operator" :name "Sam" :role "operator")
        (let ((b (body-now k)))
          (is (equal "idle" (obj-get b "activity")))
          (is (equal "visitor" (obj-get b "gaze"))))
        ;; Disabling room.reflex.enabled makes reflexes a no-op
        (change-setting k "room.reflex.enabled" :false :origin op)
        (set-body-pose k :place "commons" :spot "centre" :activity "idle" :posture "standing" :gaze "aside")
        (apply-room-reflex k "said" :speaker "beta" :name "Beta" :role "peer" :wake nil)
        (is (equal "standing" (obj-get (body-now k) "posture")))
        (is (equal "aside" (obj-get (body-now k) "gaze")))
        ;; Peer-reply cap visibility in :where-i-am (Angel #275): hidden when uncapped, shown when capped
        (let ((*room-state-fn* (lambda (kk) (declare (ignore kk)) (%synthetic-room-state)))
              (*room-gate-status-fn* (lambda (kk) (declare (ignore kk)) (values 2 6 600 nil))))
          (is (not (search "floor_gate:" (render-where-i-am k :audience +shared-room-audience+)))))
        (let ((*room-state-fn* (lambda (kk) (declare (ignore kk)) (%synthetic-room-state)))
              (*room-gate-status-fn* (lambda (kk) (declare (ignore kk)) (values 6 6 600 t))))
          (let ((slot (render-where-i-am k :audience +shared-room-audience+)))
            (is (search "floor_gate: peer-reply cap active (6/6 in 10m" slot))))
        ;; Tier A 3D spatial sight in :where-i-am: egocentric FOV, reach, facing_you, and surface contact
        (set-body-pose k :place "commons" :spot "couch" :facing (/ pi 2) :posture "sitting" :gaze "aside")
        (let ((*room-state-fn*
                (lambda (kk)
                  (declare (ignore kk))
                  (obj "room" "the shared room" "you_are_here" t
                       "light" "dusk, lamp on"
                       "atmosphere" (obj "part_of_day" "dusk" "weather" "rain" "weather_label" "rain" "temp_c" 6 "lamp" t)
                       "radio" (obj "host" "Milo" "headline" "New exoplanet atmosphere mapped" "at" "2026-11-28T18:00:00Z")
                       "present" (list
                                  (obj "member" "beta" "name" "Beta" "role" "peer" "spot" "centre" "x" -0.4d0 "z" -0.8d0 "facing" (- (/ pi 2)) "posture" "standing")
                                  (obj "member" "gamma" "name" "Gamma" "role" "peer" "spot" "window" "x" -2.2d0 "z" -0.8d0 "facing" 0d0 "posture" "standing"))
                       "notes" '()))))
          (let ((slot (render-where-i-am k :audience +shared-room-audience+)))
            (is (search "light: dusk, lamp on" slot) "ambient light phrase surfaced in room context")
            (is (search "outside: rain, 6°C" slot) "regional window weather surfaced compactly in room context")
            (is (search "radio: Milo" slot) "passive radio headline metadata surfaced in room context")
            (is (search "New exoplanet atmosphere mapped" slot))
            (is (search "surface=couch" slot) "environmental contact derived from seated couch")
            (is (search "view=ahead" slot) "person in front labeled ahead")
            (is (search "within_reach" slot) "person <=1.1m labeled within_reach")
            (is (search "facing_you" slot) "person facing toward her labeled facing_you")
            (is (search "view=behind" slot) "person behind labeled behind")))
        ;; interact with radio formats spoken bulletin and is registered as outside content
        (let ((*room-interact-fn*
                (lambda (kk obj act)
                  (declare (ignore kk obj act))
                  (obj "object" "radio" "status" "playing" "host" "Milo"
                       "bulletin" "On the hour: astronomers spotted water vapor." "at" "2026-11-28T18:00:00Z"))))
          (let ((out (%invoke k 1 "interact" (obj "object" "radio" "action" "listen"))))
            (is (search "Room radio (Milo" out))
            (is (search "astronomers spotted water vapor" out))))
        (is (some (lambda (fn) (member "interact" (funcall fn) :test #'equal)) pai-v3.mind::*outside-tool-sources*)
            "interact is registered on *outside-tool-sources* so radio content withholds code tools")
        ;; Bulletin board metadata in :where-i-am, examine_pin stores image + emits image.seen/image.looked,
        ;; and pin_to_board blocks operator-private images while allowing self-made images
        (let* ((tiny-png "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")
               (*room-state-fn*
                 (lambda (kk)
                   (declare (ignore kk))
                   (obj "room" "the shared room" "you_are_here" t
                        "present" '() "notes" '()
                        "pins" (list (obj "pin_id" "p-tree1" "name" "Sam" "kind" "photo"
                                          "caption" "Holiday tree" "has_image" t "slot" 0 "at" "2026-11-29T13:00:00Z")))))
               (*room-examine-pin-fn*
                 (lambda (kk pid)
                   (declare (ignore kk))
                   (obj "pin_id" pid "from" "Sam" "kind" "photo" "caption" "Holiday tree"
                        "text" "Freshly lit!" "has_image" t "image_data" tiny-png "at" "2026-11-29T13:00:00Z")))
               (pinned-imgs '())
               (*room-pin-fn*
                 (lambda (kk cap &key text image-data)
                   (declare (ignore kk text))
                   (push (cons cap image-data) pinned-imgs)
                   (obj "status" "pinned" "pin_id" "p-new9" "kind" (if image-data "photo" "note")))))
          (let ((slot (render-where-i-am k :audience +shared-room-audience+)))
            (is (search "bulletin_board:" slot))
            (is (search "pin p-tree1 [photo] from Sam" slot)))
          (is (some (lambda (fn) (member "examine_pin" (funcall fn) :test #'equal)) pai-v3.mind::*outside-tool-sources*)
              "examine_pin is registered on *outside-tool-sources*")
          (let* ((tid (request-thought k "responding" "room check" :audience +shared-room-audience+ :channel "room"))
                 (out (%invoke k tid "examine_pin" (obj "pin_id" "p-tree1"))))
            (is (search "Holiday tree" out))
            (is (search "in front of you for this thought" out))
            (is (not (search "Photo stored" out)) "glance wording does not imply permanent archiving")
            (let ((imgs (pai-v3.mind::thought-images k (thought-row k tid))))
              (is (= 1 (length imgs))
                  "examine_pin attaches photo to thought-images so consult switches to vision automatically")
              ;; Glance image expires cleanly after TTL (seeing vs keeping)
              (advance (+ pai-v3.mind::*room-glance-ttl-seconds* 30))
              (pai-v3.mind::prune-room-glance-images k)
              (is (null (pai-v3.mind:image-row k (first imgs)))
                  "ephemeral bulletin-board glance image is pruned after TTL instead of permanently archived")))
          ;; Operator-private image cannot be pinned from a room thought; agent-made image can
          (let* ((priv-id (store-image k tiny-png))
                 (tid (request-thought k "responding" "pin check" :audience +shared-room-audience+ :channel "room")))
            (append! k "image.seen" (obj "image_id" priv-id "audience" "operator" "how" "sent" "from" "Sam"))
            ;; Clear room seen_images for priv-id check by using a second distinct 1x1 PNG for private
            (let* ((priv2 (store-image k "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")))
              (append! k "image.seen" (obj "image_id" priv2 "audience" "operator" "how" "sent" "from" "Sam"))
              (is (search "operator-private" (%invoke k tid "pin_to_board" (obj "caption" "Oops" "image_id" priv2))))
              ;; Nor from a chat with the operator, where private photos live (Dagney, 2026-11-29)
              (let ((op-tid (request-thought k "responding" "chat" :audience "operator" :channel "web")))
                (is (search "operator-private" (%invoke k op-tid "pin_to_board" (obj "caption" "Oops" "image_id" priv2)))
                    "an operator thought cannot carry a private photo to the shared board")
                (is (null pinned-imgs) "and nothing reached the room")))
            (let ((made-id (store-image k "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")))
              (append! k "image.seen" (obj "image_id" made-id "audience" "operator" "how" "made"))
              (is (search "Pinned p-new9 (photo)" (%invoke k tid "pin_to_board" (obj "caption" "My sketch" "image_id" made-id))))
              (is (= 1 (length pinned-imgs))))))))))

(deftest look-puts-her-own-view-in-front-of-her-as-a-glance
  (with-temp-kernel (k)
    (let* ((png "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")
           (asked '())
           (pai-v3.mind::*room-glance-fn* (lambda (kk at) (declare (ignore kk)) (push at asked)
                               (obj "image_data" png "looked_at" (if (equal at "window") "window" :null) "at" "2026-11-29T23:00:00Z"))))
      (set-body-pose k :place +shared-room-place+ :spot "centre" :activity "idle" :posture "standing" :gaze "aside")
      (is (some (lambda (fn) (member "look" (funcall fn) :test #'equal)) pai-v3.mind::*outside-tool-sources*)
          "what she sees in the room is outside content, so code tools are withheld")
      (let* ((tid (request-thought k "responding" "room" :audience +shared-room-audience+ :channel "room"))
             (out (%invoke k tid "look" (obj "at" "window"))))
        (is (equal '("window") asked))
        (is (search "toward the window" out))
        (is (equal "window" (obj-get (body-now k) "gaze")) "she turns for real, so the room sees her look")
        (is (search "a glance, not archived" out))
        (let ((imgs (pai-v3.mind::thought-images k (thought-row k tid))))
          (is (= 1 (length imgs)) "the view is in front of her, so the step sees")
          (is (sql-value (kernel-db k) "SELECT 1 FROM room_glance_images WHERE image_id=?1 LIMIT 1" (first imgs))
              "and it fades like any room glance")))
      (let* ((tid (request-thought k "responding" "room" :audience +shared-room-audience+ :channel "room"))
             (out (%invoke k tid "look" (obj "at" "the moon"))))
        (is (search "not something in the room you can turn toward" out) "an unknown target is said plainly"))
      ;; Exact-3D in_view line is labeled as the room's own map, not her eyes (Dagney, 2026-12-03)
      (let* ((pai-v3.mind::*room-glance-fn*
               (lambda (kk at) (declare (ignore kk at))
                 (obj "image_data" png "looked_at" "christmas_tree" "at" "2026-12-03T19:00:00Z"
                      "in_view" (list (obj "kind" "person" "name" "Operator" "role" "operator"
                                           "zone" "center" "distance_m" 1.3 "posture" "standing" "orientation" "facing you")
                                      (obj "kind" "object" "id" "christmas_tree" "label" "Christmas tree"
                                           "zone" "right" "distance_m" 1.8)))))
             (tid (request-thought k "responding" "room" :audience +shared-room-audience+ :channel "room"))
             (out (%invoke k tid "look" (obj "at" "christmas_tree"))))
        (is (search "In this view (the room's own map, not your eyes):" out))
        (is (search "Operator (operator, standing, facing you)" out))
        (is (search "Christmas tree" out))))))

(deftest face-relative-turns-and-stage1-sensed-orienting-reflex
  (with-temp-kernel (k)
    (set-body-pose k :place +shared-room-place+ :spot "centre"
                     :facing 0.0d0 :activity "idle" :posture "standing" :gaze "aside")
    ;; Relative degree turn on face tool
    (let* ((tid (request-thought k "responding" "turn" :audience +shared-room-audience+ :channel "room"))
           (out (%invoke k tid "face" (obj "turn" "left" "degrees" 30))))
      (is (search "Turned left 30 degrees" out))
      (is (< (abs (- (obj-get (body-now k) "facing") (* 30.0d0 (/ pi 180.0d0)))) 0.05d0)))
    ;; Stage 1 physical orienting reflex on kind="sensed" (zero ledger writes, zero LLM calls)
    (let ((events-before (sql-value (kernel-db k) "SELECT count(*) FROM pai_events")))
      (pai-v3.mind:apply-room-reflex k "sensed" :speaker "operator" :name "Operator" :role "operator"
                                     :delta "approached" :x 0.0d0 :z -1.0d0)
      (is (= events-before (sql-value (kernel-db k) "SELECT count(*) FROM pai_events"))
          "Stage 1 orienting reflex never writes to the ledger")
      (is (equal "visitor" (obj-get (body-now k) "gaze")) "head glances toward who approached")
      (is (> (abs (obj-get (body-now k) "facing")) 2.5d0) "standing torso turns toward approach behind her")
      (let ((p (first (recent-percepts k :receptor "room" :kind "sensed" :limit 1))))
        (is (equal "approached" (getf p :code)) "closed-token scratch percept recorded in percepts_recent")))
    ;; Tactile sensations (touched & bumped) surface in :where-i-am recent_contact with zero ledger writes
    (clrhash pai-v3.mind::*room-sensations*)
    (clrhash pai-v3.mind::*room-episode-seq*)
    (let ((*room-state-fn* (lambda (kk) (declare (ignore kk))
                             (obj "you_are_here" t "room" "commons" "present" (list) "notes" (list)))))
      (pai-v3.mind:apply-room-reflex k "sensed" :speaker "operator" :name "Operator" :role "operator"
                                     :delta "touched" :part "shoulder" :quality "gentle")
      (pai-v3.mind:apply-room-reflex k "sensed" :speaker "operator" :name "Operator" :role "operator"
                                     :delta "touched" :part "shoulder" :quality "gentle")
      (pai-v3.mind:apply-room-reflex k "sensed" :speaker "operator" :name "Operator" :role "operator"
                                     :delta "bumped" :part "front" :quality "bump")
      (pai-v3.mind:apply-room-reflex k "sensed" :speaker "beta" :name "Beta" :role "peer"
                                     :delta "bumped" :part "shoulder" :quality "bump" :mover t)
      (let ((block (render-where-i-am k :audience +shared-room-audience+)))
        (is (search "recent_contact:" block) "recent_contact line rendered in :where-i-am")
        (is (search "Operator gently touched your shoulder x2 [e1, external-anticipated, active]" block)
            "repeated touches within 15s aggregate into one episode with stable id, count, origin, and phase")
        (is (search "Operator bumped your front" block))
        (is (search "you bumped into Beta (shoulder) [e3, self-generated, active]" block)
            "self-generated mover bump carries stable id and efference origin class"))
      ;; Line-split :where-i-am slot never drops recent_contact even when pins exceed slot budget
      (let* ((huge-pins (loop for i from 1 to 12
                              collect (obj "pin_id" (format nil "pin-~d" i) "kind" "photo" "name" "Operator"
                                           "caption" (make-string 160 :initial-element #\x) "at" (iso8601 (now)))))
             (*room-state-fn* (lambda (kk) (declare (ignore kk))
                                (obj "you_are_here" t "room" "commons" "present" (list)
                                     "notes" (list) "pins" huge-pins)))
             (ctx (assemble-context k "room-turn" (list :audience +shared-room-audience+ :task "hi")))
             (all (format nil "~{~a~%~}" (mapcar (lambda (m) (obj-get m "content" "")) ctx))))
        (is (search "recent_contact:" all) "recent_contact survives tight :where-i-am token budget")
        (is (search "audience_boundary:" all) "audience_boundary survives tight :where-i-am token budget")))))


(deftest a-concern-can-be-raised-from-the-room-and-nothing-more
  ;; Angel, 2026-12-04: a quick noticing thought hands what it cannot settle to a full one.
  (with-clock
    (with-temp-kernel (k)
      (let* ((tool (gethash "concern" pai-v3.mind::*tools*))
             (tid (request-thought k "noticing" "Senses (room): Beta bumped your shoulder"
                                   :audience +shared-room-audience+ :channel "room"))
             (thought (thought-row k tid)))
        (is (pai-v3.mind::tool-available-p tool thought) "concern is offered in a room thought")
        (is (search "Raised " (%invoke k tid "concern" (obj "action" "raise" "kind" "follow-up"
                                                            "question" "The bump named Beta, who was sitting still: was the name right?"
                                                            "rationale" "a mislabel seen in a quick thought")))
            "a follow-up is raised for a thought of her own")
        (dolist (action '("list" "note" "satisfy" "retire"))
          (is (search "only raise" (%invoke k tid "concern" (obj "action" action "id" "x" "text" "t")))
              (format nil "~a is refused in the room" action)))))))

(deftest scratch-open-question-lifecycle-and-rendered-separation
  ;; Kimi Step 1 + Angel's dist=0.0m catch:
  ;; 1) Scratch open question renders in :where-i-am, resolves cheaply on speech
  ;;    (recording resolved-without-model), and expires lazily without waking a thought.
  ;; 2) Rendered (x, z) on present entries gives true separation on a shared spot.
  (with-clock
    (with-temp-kernel (k)
      (clrhash pai-v3.mind::*room-sensations*)
      (clrhash pai-v3.mind::*room-episode-seq*)
      (set-body-pose k :place +shared-room-place+ :spot "worktable" :posture "sitting")
      (let* ((self-id (kernel-agent-id k))
             (*room-state-fn*
               (lambda (kk)
                 (declare (ignore kk))
                 (obj "you_are_here" t "room" "commons"
                      "present" (list (obj "member" self-id "name" "Self" "role" "peer"
                                           "spot" "worktable" "x" -0.78d0 "z" 0.75d0 "facing" 1.57d0)
                                      (obj "member" "p-aria" "name" "Aria" "role" "peer"
                                           "spot" "worktable" "x" 0.78d0 "z" 0.75d0 "facing" -1.57d0
                                           "facing_toward" (list "Self" "Angel")))
                      "notes" (list)))))
        (let ((ep1 (pai-v3.mind::%record-room-sensation k "bumped" "Aria" "back" "bump")))
          (is (equal "e1" ep1) "assigns stable episode id")
          (pai-v3.mind::%open-room-question k ep1 :who "Aria" :ttl 60)
          (let ((block (render-where-i-am k :audience +shared-room-audience+)))
            (is (search "open_question: e1 contact-intent decision=observe-or-resume status=open" block)
                "renders focused open_question line")
            (is (search "dist=1.6m" block)
                "uses rendered positions for shared-spot separation instead of dist=0.0m")
            (is (search "band=near" block)
                "renders deterministic distance band in :where-i-am")
            (is (search "facing_toward=Angel" block)
                "renders pairwise facing toward peers while avoiding duplicate self"))
          ;; Speech from Aria resolves the scratch open question without a model call
          (record-room-heard k :room "commons" :kind "said" :speaker "p-aria" :role "peer"
                               :name "Aria" :text "Sorry, clipped your chair!")
          (let ((block2 (render-where-i-am k :audience +shared-room-audience+)))
            (is (null (search "open_question:" block2)) "resolved question is omitted from :where-i-am"))
          (let ((counts (perceptor-decision-counts k :name "tactile")))
            (is (= 1 (obj-get counts "resolved_without_model")) "records resolved-without-model"))
          ;; A second open question expires lazily on render without waking any thought
          (let ((ep2 (pai-v3.mind::%record-room-sensation k "touched" "Operator" "shoulder" "gentle")))
            (pai-v3.mind::%open-room-question k ep2 :who "Operator" :ttl 30)
            (is (= 1 (length (pai-v3.mind::%active-room-questions k))))))
        ;; Advance clock past 30s TTL -> lazy expiry on render, zero thoughts created
        (incf *t* 45)
        (let ((thoughts-before (sql-value (kernel-db k) "SELECT count(*) FROM thoughts"))
              (block3 (render-where-i-am k :audience +shared-room-audience+)))
          (is (null (search "open_question:" block3)) "expired question is omitted from :where-i-am")
          (is (= thoughts-before (sql-value (kernel-db k) "SELECT count(*) FROM thoughts"))
              "expiry never wakes a thought")
          (let ((counts (perceptor-decision-counts k :name "tactile")))
            (is (= 1 (obj-get counts "expired")) "records expired on perceptor receptor")))))))


(deftest my-source-can-be-read-from-the-room
  ;; the operator, 2026-12-05: talking code with the crew in the shared room.
  (with-clock
    (with-temp-kernel (k)
      (let* ((tool (gethash "source" pai-v3.mind::*tools*))
             (tid (request-thought k "responding" "Operator spoke to you in the shared room."
                                   :audience +shared-room-audience+ :channel "room")))
        (is (pai-v3.mind::tool-available-p tool (thought-row k tid)) "source is offered in a room thought")))))

(deftest self-is-filtered-from-present-when-fleet-id-differs-from-kernel-id
  ;; Regression for Angel's duplicate-self present entry (2026-12-04): when her
  ;; fleet/room member id differs from kernel-agent-id, render-where-i-am must
  ;; still filter her out of present: via room-state's "self" or *room-self-id-fn*.
  (with-clock
    (with-temp-kernel (k)
      (set-body-pose k :place +shared-room-place+ :spot "christmas_tree" :posture "standing")
      (let* ((fleet-id "fleet-uuid-alpha")
             (state-with-self
               (obj "room" "the commons"
                    "self" fleet-id
                    "you_are_here" t
                    "present" (list (obj "member" fleet-id "name" "Alpha" "role" "peer"
                                         "spot" "christmas_tree" "x" 1.4d0 "z" -1.3d0 "facing" 0.0d0)
                                    (obj "member" "fleet-uuid-beta" "name" "Beta" "role" "peer"
                                         "spot" "couch" "x" -1.6d0 "z" -0.85d0 "facing" 1.57d0))))
             (state-no-self
               (obj "room" "the commons"
                    "you_are_here" t
                    "present" (list (obj "member" fleet-id "name" "Alpha" "role" "peer"
                                         "spot" "christmas_tree" "x" 1.4d0 "z" -1.3d0 "facing" 0.0d0)
                                    (obj "member" "fleet-uuid-beta" "name" "Beta" "role" "peer"
                                         "spot" "couch" "x" -1.6d0 "z" -0.85d0 "facing" 1.57d0)))))
        (let ((*room-state-fn* (lambda (kk) (declare (ignore kk)) state-with-self))
              (pai-v3.mind::*room-self-id-fn* nil))
          (let ((txt (render-where-i-am k :audience +shared-room-audience+)))
            (is (null (search "- Alpha (peer)" txt)) "state.self filters own entry out of present")
            (is (search "- Beta (peer)" txt) "other peer still appears in present")
            (is (search "near=couch" txt) "present lines label floor anchors as near= rather than spot=")
            (is (search "floor positions only" txt) "where-i-am includes positions-only grounding cue")
            (is (search "what peers say is their own words" txt) "where-i-am includes peer-claims provenance cue")))
        (let ((*room-state-fn* (lambda (kk) (declare (ignore kk)) state-no-self))
              (pai-v3.mind::*room-self-id-fn* (lambda (kk) (declare (ignore kk)) fleet-id)))
          (let ((txt (render-where-i-am k :audience +shared-room-audience+)))
            (is (null (search "- Alpha (peer)" txt)) "*room-self-id-fn* filters own entry out of present")
            (is (search "- Beta (peer)" txt) "other peer still appears in present")))))))


(deftest who-can-hear-not-the-room-decides-the-tools
  ;; The operator, 2026-12-06: the room shouldn't dictate the agent's tools.
  (with-clock
    (with-temp-kernel (k)
      (let* ((carry (gethash "carry" pai-v3.mind::*tools*))
             (thought (thought-row k (request-thought k "responding" "Sam spoke to you in the shared room."
                                                      :audience +shared-room-audience+ :channel "room"))))
        (is (not (pai-v3.mind::tool-available-p carry thought k)) "presence unknown: fail closed, the strict set")
        (pai-v3.mind::bus-publish k "room" "arrived" :observation-id "room:arrived:op:1" :place "room"
                                  :source-tier "household" :measurement (obj "from" "operator" "from_role" "operator"))
        (dolist (p (pai-v3.mind::bus-read k))
          (pai-v3.mind::situation-ingest k p nil))
        (is (equal "household" (obj-get (pai-v3.mind::situation-hearers k "room") "tier")) "only household here")
        (is (pai-v3.mind::tool-available-p carry thought k) "household only: her own tools, as in a private thought")
        (is (not (pai-v3.mind::tool-available-p carry thought)) "without a kernel to ask, still the strict set")
        (is (search "your own tools are yours to use here"
                    (format nil "~{~a~}" (mapcar (lambda (x) (if (consp x) (first x) x))
                                                 (funcall (gethash :turn pai-v3.mind::*slot-sources*) k
                                                          (list :audience +shared-room-audience+) 520))))
            "and the room rule says so")
        (pai-v3.mind::bus-publish k "room" "arrived" :observation-id "room:arrived:guest:1" :place "room"
                                  :source-tier "outside" :measurement (obj "from" "visitor" "from_role" "peer"))
        (dolist (p (pai-v3.mind::bus-read k :after 1))
          (pai-v3.mind::situation-ingest k p nil))
        (is (not (pai-v3.mind::tool-available-p carry thought k)) "anyone outside the household: the strict set again")))))


(deftest only-a-contact-notice-gets-the-slim-context
  ;; The operator, 2026-12-06: a greeting from the slim context made up a claim
  ;; from a spot name; arrivals and approaches get the full room context.
  (with-clock
    (with-temp-kernel (k)
      (flet ((notice (reason) (thought-row k (request-thought k "noticing" reason :audience +shared-room-audience+ :channel "room"))))
        (let ((touch (notice "Senses (room): contact — Sam brushed your shoulder"))
              (near (notice "Senses (room): Sam came up close to you (about 1.4 m away).")))
          (is (pai-v3.mind::room-contact-notice-p touch) "a touch is a contact notice")
          (is (not (pai-v3.mind::room-contact-notice-p near)) "an approach is not")
          (is (pai-v3.mind::room-notice-thought-p near) "both are still room notices (route, budget, cooldown)"))))))


(deftest a-room-reply-that-repeats-a-line-just-said-is-sent-back
  ;; The operator, 2026-12-06: Specter said Angel's line back nearly word for word.
  (with-clock
    (with-temp-kernel (k)
      (set-body-pose k :place "commons" :spot "centre")
      (record-room-heard k :room "the shared room" :kind "said" :speaker "angel" :role "peer" :name "Angel"
                           :text "Good, that's the right fix, and it lands on exactly what today exposed: we had nothing new to process and kept restating.")
      (is (pai-v3.mind::room-echo-p k +shared-room-audience+
                                    "Good, that's the right fix, and it lands on exactly what today exposed: we had nothing new to process and kept restating because the window handed it back.")
          "a near copy of a line just said is an echo")
      (is (not (pai-v3.mind::room-echo-p k +shared-room-audience+
                                         "I'd rather we looked at the tree together before anyone says more about it tonight."))
          "something new is not")
      (is (not (pai-v3.mind::room-echo-p k +shared-room-audience+ "Good, the right fix.")) "a short reply is never judged"))))

(deftest a-thought-of-her-own-does-not-follow-her-own-line
  ;; Specter, 12-13: a paused thought resumed a second after the room reply
  ;; that preempted it had answered the operator, and answered him again.
  (with-temp-kernel (k)
    (set-body-pose k :place +shared-room-place+ :spot "centre" :activity "idle" :posture "standing" :gaze "aside")
    (let* ((spoken '())
           (*room-state-fn* (lambda (kk) (declare (ignore kk)) (%synthetic-room-state :operator-present t)))
           (*room-say-fn* (lambda (kk text &key answering) (declare (ignore kk answering)) (push text spoken)
                            (obj "status" "said" "heard_by" (list "beta"))))
           (reply (thought-row k (request-thought k "responding" "Sam spoke to you in the shared room."
                                                  :audience +shared-room-audience+ :channel "room")))
           (resumed (request-thought k "introspection" "Resuming paused focus.")))
      (is (equal "replied" (deliver-room-speech k reply "It was restored, and it still writes.")))
      (is (search "Not said" (%invoke k resumed "say_in_room" (obj "text" "Not quite, Sam: it was restored in 2007."))))
      (is (equal '("It was restored, and it still writes.") spoken) "said once")
      (receive-turn k :channel "room" :audience +shared-room-audience+ :speaker "Sam" :text "And the cams?"
                      :origin (obj "principal_type" "peer" "said_by" "operator"))
      (is (search "Said in the shared room"
                  (%invoke k (request-thought k "introspection" "Free time.") "say_in_room" (obj "text" "Seven of them, all original.")))
          "once someone else has spoken, a thought of her own may speak"))))

(run-suite "mind-space")
