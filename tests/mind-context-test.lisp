(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)

(defun seed-persona (k)
  (append! k "persona.instructions.set" (obj "revision" 1 "text" "I do not fabricate."))
  (append! k "persona.profile.set" (obj "persona_id" "test" "revision" 3
                                        "identity" "I am Test Agent." "voice" "I speak plainly."))
  (append! k "persona.tone.set" (obj "text" "Warm and brief."))
  (append! k "self.trait.adopted" (obj "trait_id" "t1" "text" "I follow up." "reason" "operator asked"
                                       "proposed_by" "operator")))

(defun last-assembly (k)
  (event-payload (event-by-id k (sql-value (kernel-db k) "SELECT event_id FROM pai_events WHERE agent_id=?1 AND event_type=?2 ORDER BY storage_sequence DESC LIMIT 1"
                                           (kernel-agent-id k) "context.assembled"))))

(deftest identity-renders-in-declared-order-with-fingerprint
  (with-temp-kernel (k)
    (seed-persona k)
    (multiple-value-bind (text fp) (render-identity k)
      (is (< (search "I do not fabricate" text) (search "I am Test Agent" text)
             (search "I speak plainly" text) (search "I follow up" text) (search "Warm" text)))
      (is (= 64 (length fp)))
      (is (null (search "Warm" (render-identity k :operator-facing nil))) "tone only for the operator")
      (append! k "self.trait.retired" (obj "trait_id" "t1" "reason" "outgrown"))
      (multiple-value-bind (text2 fp2) (render-identity k)
        (is (null (search "I follow up" text2)))
        (is (string/= fp fp2) "fingerprint changes with identity")))))

(deftest assembly-puts-identity-first-and-records-a-manifest
  (with-temp-kernel (k)
    (seed-persona k)
    (receive-turn k :channel "web" :audience "operator" :speaker "Operator" :text "Hi"
                    :origin (obj "principal_type" "operator"))
    (let* ((kept (gethash :recollection pai-v3.mind::*slot-sources*))
           (messages (progn (remhash :recollection pai-v3.mind::*slot-sources*)
                            (unwind-protect (assemble-context k "operator-turn" (list :audience "operator" :task "Reply."))
                              (setf (gethash :recollection pai-v3.mind::*slot-sources*) kept)))))
      (is (search "I am Test Agent" (obj-get (first messages) "content")) "stable prefix first")
      ;; Conversation is rendered as alternating user/assistant messages outside the system prompt (v3-yh2).
      (is (equal "user" (obj-get (car (last messages)) "role")))
      (is (search "Operator: Hi" (obj-get (car (last messages)) "content")))
      (is (search "Reply." (obj-get (car (last messages)) "content")) "trailing user turn coalesces with task")
      (is (not (search "## Conversation" (obj-get (second messages) "content"))) "not inside the system prompt")
      (let* ((a (last-assembly k))
             (slots (obj-get a "slots")))
        (is (= 64 (length (obj-get a "persona_fingerprint"))))
        (is (string= "ok" (obj-get (find "dialogue" slots :key (lambda (s) (obj-get s "slot")) :test #'equal) "status")))
        (is (search "unavailable" (obj-get (find "recollection" slots :key (lambda (s) (obj-get s "slot")) :test #'equal) "status"))
            "a missing source is reported, not fatal")))))

(deftest failing-source-degrades-only-its-slot
  (with-temp-kernel (k)
    (let ((kept (gethash :recollection pai-v3.mind::*slot-sources*)))
      (define-slot-source :recollection (kernel request max) (error "index missing"))
      (unwind-protect
           (let ((messages (assemble-context k "operator-turn" (list :audience "operator" :task "x"))))
             (is (= 3 (length messages)))
             (is (search "unavailable: index missing"
                         (obj-get (find "recollection" (obj-get (last-assembly k) "slots")
                                        :key (lambda (s) (obj-get s "slot")) :test #'equal)
                                  "status"))))
        (setf (gethash :recollection pai-v3.mind::*slot-sources*) kept)))))

(deftest other-audiences-never-see-operator-dialogue
  (with-temp-kernel (k)
    (receive-turn k :channel "web" :audience "operator" :speaker "Operator"
                    :text "My salary is private" :origin (obj "principal_type" "operator"))
    (let ((messages (assemble-context k "private-cognition" (list :audience "person:guest" :task "x"))))
      (is (notany (lambda (m) (search "salary" (or (obj-get m "content") ""))) messages)))))

(deftest slot-budgets-are-respected
  (with-temp-kernel (k)
    (dotimes (i 400)
      (receive-turn k :channel "web" :audience "operator" :speaker "Operator"
                      :text (format nil "message ~d with a fair number of words in it to take space" i)
                      :origin (obj "principal_type" "operator")))
    (assemble-context k "operator-turn" (list :audience "operator" :task "x"))
    (let ((d (find "dialogue" (obj-get (last-assembly k) "slots") :key (lambda (s) (obj-get s "slot")) :test #'equal)))
      (is (<= (obj-get d "tokens") 4000)))))

(deftest no-slot-of-either-profile-fails-to-fill
  (with-temp-kernel (k)
    (pai-v3.mind::raise-concern k "Is anything broken?")
    (dolist (profile '("operator-turn" "private-cognition"))
      (pai-v3.mind::assemble-context k profile (list :audience "operator" :task "hello"))
      (let ((slots (obj-get (event-payload (event-by-id k (ledger-head k))) "slots")))
        (dolist (slot (remove-if (lambda (s) (member (obj-get s "slot") '("recall" "restricted") :test #'equal)) slots))
          ;; Recall needs the embedding service, which tests do not run.
          (is (not (search "unavailable" (obj-get slot "status")))
              (format nil "~a in ~a: ~a" (obj-get slot "slot") profile (obj-get slot "status"))))
        (is (find "concerns" slots :key (lambda (s) (obj-get s "slot")) :test #'equal))
        (is (equal "ok" (obj-get (find "concerns" slots :key (lambda (s) (obj-get s "slot")) :test #'equal) "status"))
            "an open concern reaches the context")))))

(deftest a-reply-is-asked-with-the-operators-words-and-a-transcript-in-order
  (with-temp-kernel (k)
    (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text "first message"
                    :origin (obj "principal_type" "operator"))
    (deliver-reply k :channel "web" :audience "operator" :text "first answer")
    (let* ((turn (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text "Do you see my kids in your graph?"
                                 :origin (obj "principal_type" "operator")))
           (id (request-thought k "responding" "The operator spoke." :channel "web" :source-event-id (event-id turn)))
           (messages (funcall pai-v3.mind::*assemble-thought-context* k (thought-row k id) nil))
           (chat (cddr messages))
           (last (car (last messages))))
      ;; Alternating user -> assistant -> user, with no duplicate current turn and pure assistant voice (v3-yh2).
      (is (equal '("user" "assistant" "user") (mapcar (lambda (m) (obj-get m "role")) chat)))
      (is (search "first message" (obj-get (first chat) "content")))
      (is (uiop:string-prefix-p "first answer · " (obj-get (second chat) "content")) "assistant turn carries their own words without synthetic Me: prefix, and its local time trailing")
      (is (equal "user" (obj-get last "role")))
      (is (search "Do you see my kids in your graph?" (obj-get last "content")) "the task is the operator's words")
      (is (not (search "Do you see my kids" (obj-get (first chat) "content"))) "current turn is not duplicated in prior dialogue"))))

(deftest private-slots-are-blocked-before-their-producers-run
  (with-temp-kernel (k)
    (let ((saved (gethash :present pai-v3.mind::*slot-sources*)) (calls 0))
      (unwind-protect
           (progn
             (define-slot-source :present (kernel request max)
               (incf calls) (list "SYNTHETIC_OPERATOR_CALENDAR"))
             (dolist (audience '("peer:beta" "coding-agent" "person:guest"))
               (is (null (funcall (gethash :present pai-v3.mind::*slot-sources*) k (list :audience audience) 300)))
               (multiple-value-bind (rows used status)
                   (pai-v3.mind::%fill k :present (list :audience audience) 300)
                 (is (null rows)) (is (= 0 used)) (is (equal "withheld" status))))
             (is (= 0 calls))
             (dolist (audience '("operator" "external"))
               (is (funcall (gethash :present pai-v3.mind::*slot-sources*) k (list :audience audience) 300)))
             (is (= 2 calls)))
        (setf (gethash :present pai-v3.mind::*slot-sources*) saved)))))

(deftest both-context-profiles-protect-private-state-and-preserve-operator-reflection
  (with-temp-kernel (k)
    (let ((closed (raise-concern k "SYNTHETIC_CLOSED_CONCERN")))
      (close-concern k closed "satisfied" "SYNTHETIC_PRIVATE_CONCLUSION"))
    (raise-concern k "SYNTHETIC_OPEN_CONCERN" :rationale "Synthetic fixture")
    (append! k "drive.triggered" (obj "drive" "curiosity" "amount" 0.2 "target" "SYNTHETIC_PRIVATE_TARGET"))
    (append! k "google.account.connected" (obj "account" "test" "scopes" "" "mail_since_ms" 0))
    (sql-exec (kernel-db k) "INSERT INTO calendar_events VALUES('test','c1','SYNTHETIC_CALENDAR',?1,?2,NULL,?1,1)"
              (iso8601 (+ (now) 3600)) (iso8601 (+ (now) 7200)))
    (sql-exec (kernel-db k) "INSERT INTO attention_stream(event_id,account,at,noticed,reason,escalated,set_aside) VALUES(1,'test',?1,1,'new-items',?2,'[]')"
              (now-iso8601) (json-encode (list (obj "text" "SYNTHETIC_MAIL"))))
    (dolist (profile '("operator-turn" "private-cognition"))
      (dolist (audience '("peer:beta" "coding-agent" "person:guest"))
        (let ((text (json-encode (assemble-context k profile (list :audience audience :task "A public topic")))))
          (dolist (marker '("SYNTHETIC_CLOSED_CONCERN" "SYNTHETIC_PRIVATE_CONCLUSION" "SYNTHETIC_OPEN_CONCERN"
                            "SYNTHETIC_PRIVATE_TARGET" "SYNTHETIC_CALENDAR" "SYNTHETIC_MAIL"))
            (is (not (search marker text)) marker))))
      (let ((text (json-encode (assemble-context k profile (list :audience "operator" :reflecting t :task "Review")))))
        (dolist (marker '("SYNTHETIC_OPEN_CONCERN" "SYNTHETIC_PRIVATE_TARGET" "SYNTHETIC_CALENDAR" "SYNTHETIC_MAIL"))
          (is (search marker text) marker))
        ;; Closed concerns' conclusions: private thinking only (operator, 2026-11-07).
        (if (equal profile "operator-turn")
            (is (not (search "SYNTHETIC_PRIVATE_CONCLUSION" text)) "not in a conversation")
            (is (search "SYNTHETIC_PRIVATE_CONCLUSION" text) "in private thinking"))))
    (let ((text (json-encode (assemble-context k "private-cognition" (list :audience "external" :task "Appraise")))))
      (is (search "SYNTHETIC_CALENDAR" text))
      (is (search "SYNTHETIC_MAIL" text))
      (is (not (search "SYNTHETIC_OPEN_CONCERN" text)))
      (is (not (search "SYNTHETIC_PRIVATE_TARGET" text))))))

(deftest new-slot-sources-default-to-operator-only
  (with-temp-kernel (k)
    (unwind-protect
         (progn
           (define-slot-source :synthetic-unreviewed (kernel request max) (list "PRIVATE"))
           (is (funcall (gethash :synthetic-unreviewed pai-v3.mind::*slot-sources*) k (list :audience "operator") 10))
           (is (null (funcall (gethash :synthetic-unreviewed pai-v3.mind::*slot-sources*) k (list :audience "peer:beta") 10))))
      (remhash :synthetic-unreviewed pai-v3.mind::*slot-sources*))))

(deftest recent-activity-is-one-compact-line-per-thought
  ;; Bead v3-okh.16: each row used to quote the thought's whole prompt.
  (with-temp-kernel (k)
  (change-setting k "time.zone" "America/Toronto" :origin (obj "principal_type" "operator"))
  (let ((review (pai-v3.mind::%activity-line k
                 (format nil "Check ONE proposed post for the crew forum. This is a light crew review...~%~a" (make-string 2000 :initial-element #\x))
                 "sent" "ended" "2026-10-25T20:37:00Z"))
        (long (pai-v3.mind::%activity-line k
               (format nil "Quiet time. You are looking into one of your concerns (c-1, curiosity): why the brief is late.~%~a" (make-string 3000 :initial-element #\y))
               (make-string 3000 :initial-element #\z) "ended" "2026-10-25T20:37:00Z")))
    (is (search "Reviewed a draft before it was sent -> ended: sent" review))
    (is (< (length review) 120))
    (is (< (length long) 700) "a long prompt and outcome become one bounded line")
    (is (search "Quiet time. You are looking into one of your concerns" long))
    ;; Operator, 2026-11-07: an 11-12 UTC stretch was read as 11 pm to midnight.
    (is (search "[Sun 2026-10-25 16:37 EDT]" review) "in the operator's time, the zone named")
    (is (null (search "UTC" review))))))

(deftest older-long-tool-results-are-shortened-in-the-replay
  (with-temp-kernel (k)
    (let ((id (request-thought k "introspection" "SYNTHETIC reading")))
      (dotimes (i 6)
        (pai-v3.mind::%record-text k id "tool_call" "" "tool" "source" "call_id" (format nil "c~d" i) "arguments" "{}")
        (pai-v3.mind::%record-text k id "tool_result" (make-string 5000 :initial-element (code-char (+ 97 i))) "tool" "source" "call_id" (format nil "c~d" i)))
      (let* ((results (remove-if-not (lambda (m) (equal "tool" (obj-get m "role"))) (pai-v3.mind::%replay-messages k id))))
        (is (= 6 (length results)))
        (is (search "shortened here to save space" (obj-get (first results) "content")))
        (is (search "call_id c0 and part 0" (obj-get (first results) "content")))
        (is (< (length (obj-get (second results) "content")) 1500))
        (is (= 5000 (length (obj-get (third results) "content"))) "the newest four stay whole")
        (is (= 5000 (length (obj-get (sixth results) "content"))))
        (is (= 5000 (length (funcall (pai-v3.mind::tool-run (gethash "read_result" pai-v3.mind::*tools*)) k id (obj "call_id" "c0" "part" 0))))
            "read_result still gives the whole of it"))
      ;; Bead v3-qwh: a re-read stays whole however many results follow it.
      (pai-v3.mind::%record-text k id "tool_call" "" "tool" "read_result" "call_id" "r0" "arguments" "{\"call_id\":\"c0\",\"part\":0}")
      (pai-v3.mind::%record-text k id "tool_result" (make-string 5000 :initial-element #\a) "tool" "read_result" "call_id" "r0")
      (dotimes (i 5)
        (pai-v3.mind::%record-text k id "tool_call" "" "tool" "source" "call_id" (format nil "d~d" i) "arguments" "{}")
        (pai-v3.mind::%record-text k id "tool_result" (make-string 5000 :initial-element #\q) "tool" "source" "call_id" (format nil "d~d" i)))
      (let* ((messages (pai-v3.mind::%replay-messages k id))
             (re-read (find "r0" messages :key (lambda (m) (obj-get m "tool_call_id")) :test #'equal))
             (other (find "d0" messages :key (lambda (m) (obj-get m "tool_call_id")) :test #'equal)))
        (is (= 5000 (length (obj-get re-read "content"))) "what was read again stays whole")
        (is (search "usually already used it" (obj-get other "content")) "others are still shortened, and say so honestly")))))

(deftest a-thought-thinks-from-the-same-frame-on-every-call
  ;; Bead v3-okh.16: the same opening messages each call, so a provider can
  ;; serve the repeated prefix from its cache.
  (with-temp-kernel (k)
    (seed-persona k)
    (let* ((thought (thought-row k (request-thought k "introspection" "SYNTHETIC look into something")))
           (first-frame (pai-v3.mind::thought-frame k thought "TOOLS"))
           (assembled (lambda () (sql-value (kernel-db k) "SELECT count(*) FROM pai_events WHERE agent_id=?1 AND event_type=?2 LIMIT 1"
                                            (kernel-agent-id k) "context.assembled"))))
      (append! k "turn.received" (obj "channel" "web" "audience" "operator" "speaker" "Sam" "text" "SYNTHETIC something new"
                                      "origin" (obj "principal_type" "operator")))
      (is (eq first-frame (pai-v3.mind::thought-frame k thought "TOOLS")) "reused as it was, whatever happened since")
      (is (= 1 (funcall assembled)) "assembled once")
      (pai-v3.mind::thought-frame k thought "OTHER TOOLS")
      (is (= 2 (funcall assembled)) "a changed tool set builds it again")
      (let ((system (obj-get (first first-frame) "content")))
        (is (< (search "I do not fabricate" system) (search "TOOLS" system) (search "Private thought" system))
            "identity, then the tools, then what is particular to this thought"))
      (let ((now-text (obj-get (second first-frame) "content")))
        (is (< (search "## About me" now-text :end2 (length now-text)) (or (search "## Now" now-text) most-positive-fixnum))
            "the clock comes last")))))

(deftest the-rule-about-ending-a-turn-is-read-last
  ;; Operator report 2026-10-31: a fast model promised and stopped; the rule
  ;; stood only at the top. It is now the last thing in context, for every audience.
  (with-temp-kernel (k)
    (dolist (audience '("operator" "peer:nova"))
      (let* ((messages (assemble-context k "operator-turn" (list :audience audience :task "x")))
             (text (format nil "~{~a~%~}" (mapcar (lambda (m) (obj-get m "content")) messages))))
        (is (search "Never end by saying what you are about to do" text) audience)
        (is (> (search "Never end by saying what you are about to do" text) (search "It is " text))
            "after the clock, nearest the answer")))))

(deftest a-voice-turn-asks-for-a-short-spoken-answer
  ;; Operator 2026-11-02: through the avatar, replies ran long. A turn the avatar
  ;; marks as voice gets a rule for spoken answers; a typed one does not.
  (with-temp-kernel (k)
    (flet ((context-for (mode)
             (let* ((origin (obj "principal_type" "operator" "channel" "web"))
                    (turn (progn (when mode (setf (gethash "mode" origin) mode))
                                 (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text "hi" :origin origin)))
                    (thought (request-thought k "responding" "The operator spoke." :channel "web" :source-event-id (event-id turn)))
                    (messages (assemble-context k "operator-turn" (list :audience "operator" :task "x" :thought-id thought))))
               (format nil "~{~a~%~}" (mapcar (lambda (m) (obj-get m "content")) messages)))))
      (let ((spoken (context-for "voice")) (typed (context-for nil)))
        (is (search "This message came by voice" spoken) "a voice turn gets the rule")
        (is (search "Never end by saying what you are about to do" spoken) "and keeps the turn-ending rule")
        (is (not (search "This message came by voice" typed)) "a typed turn does not"))
      ;; A plugin's note (here, what an avatar can perform) joins the rule, for voice turns only.
      (let ((pai-v3.mind::*voice-turn-notes* (list (lambda (kernel) (declare (ignore kernel)) "You can *wave*."))))
        (is (search "You can *wave*." (context-for "voice")) "a plugin's note joins a voice turn")
        (is (not (search "You can *wave*." (context-for nil))) "and only a voice turn")))))

(deftest an-uncertain-hearing-is-said-and-a-clear-one-is-not
  ;; Bead v3-617: the page keeps how it heard a spoken turn; a thought is told
  ;; only when the recognizer was unsure or heard it two ways.
  (with-temp-kernel (k)
    (flet ((context-for (text hearing)
             (let* ((origin (obj "principal_type" "operator" "channel" "web" "mode" "voice" "hearing" hearing))
                    (turn (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text text :origin origin))
                    (thought (request-thought k "responding" "The operator spoke." :channel "web" :source-event-id (event-id turn))))
               (format nil "~{~a~%~}" (mapcar (lambda (m) (obj-get m "content"))
                                              (assemble-context k "operator-turn" (list :audience "operator" :task "x" :thought-id thought)))))))
      (let ((unsure (context-for "always Friday" (obj "confidence" 0.41d0 "alternative" "all ways fried eggs")))
            (clear (context-for "what time is it" (obj "confidence" 0.93d0 "alternative" "what time is it")))
            (two-ways (context-for "pick up at two" (obj "confidence" 0.9d0 "alternative" "pick up a stew"))))
        (is (search "with low confidence (0.41)" unsure) "low confidence is said, with the number")
        (is (search "\"all ways fried eggs\"" unsure) "and the other reading")
        (is (search "check with the operator before acting" unsure))
        (is (not (search "How the page heard" clear)) "a clear hearing whose other reading is the same says nothing")
        (is (and (search "\"pick up a stew\"" two-ways) (not (search "low confidence" two-ways)))
            "a confident hearing with a different other reading names only that")))))

(deftest a-voice-only-tool-is-offered-only-on-voice-turns
  ;; Operator 2026-11-02: the agent should be able to animate its avatar on
  ;; command, but only while talking through the avatar.
  (with-temp-kernel (k)
    (let ((pai-v3.mind::*tools* (alexandria:copy-hash-table pai-v3.mind::*tools*)))
      (define-tool "test_wave" :description "Wave." :available :operator-trust :voice-only t
        :run (lambda (kernel id args) (declare (ignore kernel id args)) "waved"))
      (flet ((thought-for (mode)
               (let* ((origin (obj "principal_type" "operator" "channel" "web"))
                      (turn (progn (when mode (setf (gethash "mode" origin) mode))
                                   (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text "hi" :origin origin))))
                 (thought-row k (request-thought k "responding" "The operator spoke." :channel "web" :source-event-id (event-id turn))))))
        (let ((tool (gethash "test_wave" pai-v3.mind::*tools*))
              (spoken (thought-for "voice")) (typed (thought-for nil)))
          (is (pai-v3.mind::tool-usable-p k tool spoken) "usable on a voice turn")
          (is (not (pai-v3.mind::tool-usable-p k tool typed)) "not on a typed one")
          (is (member "test_wave" (mapcar #'tool-name (tools-in-hand spoken (list tool) nil)) :test #'equal)
              "and in hand without picking it up")
          ;; operator, 2026-11-22: also on a typed turn while an avatar page is open.
          (let ((open nil))
            (setf (pai-v3.mind::tool-also-when tool) (lambda (kernel thought) (declare (ignore kernel thought)) open))
            (is (not (pai-v3.mind::tool-usable-p k tool typed)) "a typed turn with no page: not offered")
            (setf open t)
            (is (pai-v3.mind::tool-usable-p k tool typed) "a typed turn with the page open: offered")))))))


(deftest plugins-can-listen-to-every-thoughts-activity
  (let* ((seen '())
         (pai-v3.mind:*activity-hook* nil)
         (pai-v3.mind:*activity-listeners*
           (list (lambda (thought kind detail) (declare (ignore detail)) (error "a broken listener ~a ~a" thought kind))
                 (lambda (thought kind detail) (push (list (getf thought :origin) kind (obj-get detail "tool_name")) seen)))))
    (pai-v3.mind::%activity '(:origin "concern" :audience "self") "tool-start" "tool_name" "read_book")
    (is (equal '(("concern" "tool-start" "read_book")) seen) "heard even with no operator view, past a broken listener")))

(deftest draft-review-thoughts-do-not-crowd-activity-window
  ;; Bead v3-j2u.9: mechanical draft-review thoughts ate context.cull.keep_newest
  ;; and pushed a 37-minute-old pause-ask thought out of the protected window.
  (with-temp-kernel (k)
    (let ((real (request-thought k "introspection" "You paused Reading the chapter 30 min ago." :audience "operator")))
      (append! k "thought.ended" (obj "thought_id" real "outcome" "concluded" "summary" "Decided to resume after checking notes."))
      (dotimes (i 3)
        (let ((rev (request-thought k "work" "Check ONE proposed post for the crew forum." :audience "peer:crew")))
          (append! k "thought.ended" (obj "thought_id" rev "outcome" "concluded" "summary" "{\"decision\":\"send\"}"))))
      (let ((w-ref (pai-v3.mind::activity-window k "operator" :reflecting t))
            (w-op (pai-v3.mind::activity-window k "operator" :reflecting nil)))
        (is (= 1 (length w-ref)) "draft-review thoughts omitted from reflecting activity window")
        (is (search "Decided to resume" (third (first w-ref))) "real conclusion kept in reflecting window")
        (is (= 1 (length w-op)) "draft-review thoughts omitted from operator activity window")
        (is (search "Decided to resume" (third (first w-op))) "real conclusion kept in operator window too")))))

(deftest operator-turn-dialogue-enforces-strict-alternation-and-preserves-gap-marker
  ;; Bead v3-yh2: consecutive same-role rows coalesce, leading assistant/notice
  ;; rows get a user bridge (for Anthropic/Gemini), gap marker survives on task,
  ;; and private-cognition keeps its system-prompt Recent conversation section.
  (with-clock
    (with-temp-kernel (k)
      ;; 1. Leading proactive notice with no prior user turn still starts with role=user.
      (post-notice k :channel "web" :audience "operator" :text "Your morning brief is ready.")
      (let* ((t1 (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text "Thanks!"
                               :origin (obj "principal_type" "operator")))
             (id1 (request-thought k "responding" "The operator spoke." :channel "web" :source-event-id (event-id t1)))
             (chat1 (cddr (funcall pai-v3.mind::*assemble-thought-context* k (thought-row k id1) nil))))
        (is (equal '("user" "assistant" "user") (mapcar (lambda (m) (obj-get m "role")) chat1)))
        (is (search "Conversation continued" (obj-get (first chat1) "content")))
        (is (uiop:string-prefix-p "Your morning brief is ready. · " (obj-get (second chat1) "content")))
        (is (search "Thanks!" (obj-get (third chat1) "content"))))
      ;; 2. Consecutive replies/notices coalesce into one assistant turn within a scene.
      (deliver-reply k :channel "web" :audience "operator" :text "You're welcome.")
      (post-notice k :channel "web" :audience "operator" :text "One more update.")
      (let* ((t-same (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text "Got both!"
                                   :origin (obj "principal_type" "operator")))
             (id-same (request-thought k "responding" "The operator spoke." :channel "web" :source-event-id (event-id t-same)))
             (chat-same (cddr (funcall pai-v3.mind::*assemble-thought-context* k (thought-row k id-same) nil)))
             (last-asst (find "assistant" (reverse chat-same) :key (lambda (m) (obj-get m "role")) :test #'equal)))
        (is (search "You're welcome." (obj-get last-asst "content")))
        (is (search "One more update." (obj-get last-asst "content")) "consecutive assistant messages coalesce"))
      ;; 3. After an 8-hour silence with no LLM scene summary yet, turns stay intact
      ;;    (no partial-string card fabricated), unanswered user turns coalesce, and gap marker survives.
      (advance (* 8 3600))
      (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text "Back again."
                    :origin (obj "principal_type" "operator"))
      (let* ((t2 (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text "How did the night go?"
                               :origin (obj "principal_type" "operator")))
             (id2 (request-thought k "responding" "The operator spoke." :channel "web" :source-event-id (event-id t2)))
             (msgs2 (funcall pai-v3.mind::*assemble-thought-context* k (thought-row k id2) nil))
             (chat2 (cddr msgs2))
             (roles (mapcar (lambda (m) (obj-get m "role")) chat2)))
        (is (equal "user" (first roles)) "never starts with assistant")
        (is (equal "user" (car (last roles))) "always ends with user")
        (is (loop for (a b) on roles while b never (equal a b)) "strictly alternating roles")
        (let ((last-user (obj-get (car (last chat2)) "content")))
          (is (not (search "[Before this conversation" last-user)) "never fabricates partial-string card before LLM summary")
          (is (search "it's been 8 hours since Sam's last message" last-user) "gap marker kept when no doorway card rendered")
          (is (search "Back again." last-user) "unanswered prior user turn coalesces with current turn")
          (is (search "How did the night go?" last-user))))
      ;; 4. Private cognition keeps Recent conversation inside the system prompt.
      (let ((priv (assemble-context k "private-cognition" (list :audience "operator" :task "Reflect."))))
        (is (= 3 (length priv)))
        (is (search "## Recent conversation" (obj-get (second priv) "content")))))))

(defun %fake-scene-transport (fn)
  "Mock LLM transport calling FN with parsed messages and returning its reply string."
  (lambda (url headers body &key stream-fn timeout)
    (declare (ignore url headers stream-fn timeout))
    (let ((reply (funcall fn (obj-get (json-parse body) "messages"))))
      (values 200 nil (json-encode (obj "choices" (list (obj "message" (obj "role" "assistant" "content" reply)
                                                             "finish_reason" "stop"))
                                        "usage" (obj "prompt_tokens" 120 "completion_tokens" 45 "cost" 0.0001)))))))

(defun %drain-scene-work (k)
  (loop repeat 20 until (eq :idle (run-scheduler-step k))))

(deftest doorway-card-renders-llm-scene-summaries-with-ephemeral-bridge
  ;; Stage 2 (v3-whh): off-hot-path LLM scene summaries power the doorway card with
  ;; zero partial-string concatenation, zero machinery IDs, zero raw prompt reasons,
  ;; and a render-time-only "(continuing)" bridge keeping the incoming turn separate.
  (with-clock
    (with-temp-kernel (k)
      (let* ((calls '())
             (*thought-provider*
               (make-provider-profile
                :name "test" :base-url "http://fake" :model "small-summary-m"
                :transport (%fake-scene-transport
                            (lambda (msgs)
                              (push msgs calls)
                              (let ((prompt (obj-get (second msgs) "content")))
                                (if (search "Finished conversation:" prompt)
                                    "Sam mentioned heading for a hot bath because their shoulders were sore, and I wished them a good soak."
                                    "On my own while Sam soaked, I compared oak and pine echo times in the timber-frame acoustics notes."))))))
             (*budget* (list :daily-microusd 100000000 :operator-reserve 0.2)))
        (change-setting k "time.zone" "America/Toronto" :origin (obj "principal_type" "operator"))
        (receive-turn k :channel "web" :audience "operator" :speaker "Sam"
                      :text "Thinking about taking a hot bath, my shoulders are sore."
                      :origin (obj "principal_type" "operator"))
        (deliver-reply k :channel "web" :audience "operator"
                       :text "Nine o'clock — plenty of evening left, go enjoy the soak!")
        ;; 20 min later: one substantive quiet-time thought + one mechanical review.
        (advance (* 20 60))
        (let ((real-tid (request-thought k "introspection" "Free time. Read acoustics notes." :audience "operator"))
              (mech-tid (request-thought k "work" "Check ONE proposed post for the crew forum." :audience "operator")))
          (append! k "thought.ended" (obj "thought_id" real-tid "outcome" "concluded"
                                          "summary" "Compared oak vs pine echo times in the timber-frame acoustics notes."))
          (append! k "thought.ended" (obj "thought_id" mech-tid "outcome" "concluded"
                                          "summary" "{\"decision\":\"send\"}")))
        ;; 55 min later (75 min total >= 45 min break): run off-hot-path scene summarization.
        (advance (* 55 60))
        (request-scene-summaries k)
        (%drain-scene-work k)
        (is (= 2 (length calls)) "one conversation summary + one between-scenes summary")
        (is (every (lambda (m) (search "strictly in past tense throughout" (obj-get (first m) "content"))) calls)
            "both conversation and between-scenes prompts require past tense throughout")
        ;; Incoming turn in Scene 2 sees the clean LLM doorway card + ephemeral bridge + separate user turn.
        (let* ((t2 (receive-turn k :channel "web" :audience "operator" :speaker "Sam"
                                 :text "Back from the bath — how are things?"
                                 :origin (obj "principal_type" "operator")))
               (id2 (request-thought k "responding" "The operator spoke." :channel "web" :source-event-id (event-id t2)))
               (chat (cddr (funcall pai-v3.mind::*assemble-thought-context* k (thought-row k id2) nil)))
               (roles (mapcar (lambda (m) (obj-get m "role")) chat))
               (card (obj-get (first chat) "content"))
               (bridge (obj-get (second chat) "content"))
               (live-turn (obj-get (third chat) "content")))
          (is (equal '("user" "assistant" "user") roles)
              "doorway card, ephemeral assistant bridge, and operator's live turn stay 3 distinct messages")
          (is (cl-ppcre:scan "^\\[Before this conversation — earlier chat ended [A-Z][a-z]{2} [0-9]{4}-[0-9]{2}-[0-9]{2} " card)
              "header anchors both ends with full operator-local calendar dates")
          (is (search "followed by a 1h 15m gap until " card))
          (is (search "Earlier conversation (summary): Sam mentioned heading for a hot bath" card))
          (is (search "During that 1h 15m gap (summary): On my own while Sam soaked, I compared oak and pine echo times" card))
          (is (not (search "events #" card)) "no machinery event IDs")
          (is (not (search "thoughts #" card)) "no machinery thought IDs")
          (is (not (search "ledger-replay" card)) "no ledger-replay jargon")
          (is (not (search "UTC" card)) "operator-local time only")
          (is (equal "(continuing)" bridge) "minimal assistant bridge separates card from live greeting")
          (is (search "Back from the bath" live-turn) "operator's live turn stands as its own message")
          (is (not (search "Before this conversation" live-turn)) "operator's turn is not glued onto the card")
          ;; Bridge is strictly render-time: never written to working_dialogue.
          (is (null (sql-rows (kernel-db k)
                              "SELECT event_id FROM working_dialogue WHERE audience='operator' AND rendered LIKE '%(continuing)%' LIMIT 1"))
              "ephemeral bridge never enters working_dialogue"))
        ;; Continuing inside Scene 2 preserves [user:card, assistant:(continuing), user:turn1, assistant:reply1, user:turn2].
        (deliver-reply k :channel "web" :audience "operator" :text "Welcome back! Quiet evening here.")
        (advance (* 3 60))
        (let* ((t3 (receive-turn k :channel "web" :audience "operator" :speaker "Sam"
                                 :text "Glad to hear it."
                                 :origin (obj "principal_type" "operator")))
               (id3 (request-thought k "responding" "The operator spoke." :channel "web" :source-event-id (event-id t3)))
               (chat3 (cddr (funcall pai-v3.mind::*assemble-thought-context* k (thought-row k id3) nil))))
          (is (equal '("user" "assistant" "user" "assistant" "user")
                     (mapcar (lambda (m) (obj-get m "role")) chat3)))
          (is (search "[Before this conversation — " (obj-get (first chat3) "content")))
          (is (equal "(continuing)" (obj-get (second chat3) "content")))
          (is (search "Back from the bath" (obj-get (third chat3) "content")))
          (is (search "Welcome back!" (obj-get (fourth chat3) "content")))
          (is (search "Glad to hear it." (obj-get (fifth chat3) "content"))))))))

(deftest doorway-card-groups-proactive-notices-and-never-leaks-raw-reasons-or-peers
  ;; 40-hour gap with 3 proactive notices, an aging-out-of-view raw-prompt thought,
  ;; an empty-outcome thought, overheard speech, and a peer thought:
  ;; - notices never evict or masquerade as the last real conversation;
  ;; - full un-truncated notices (past the salutation) and concrete outcomes reach the between prompt;
  ;; - raw prompt reasons, bare status words, and peer secrets never enter the prompt or card.
  (with-clock
    (with-temp-kernel (k)
      (let* ((conv-prompt nil)
             (between-prompt nil)
             (*thought-provider*
               (make-provider-profile
                :name "test" :base-url "http://fake" :model "small-summary-m"
                :transport (%fake-scene-transport
                            (lambda (msgs)
                              (let ((u (obj-get (second msgs) "content")))
                                (if (search "Finished conversation:" u)
                                    (progn (setf conv-prompt u)
                                           "Sam and I reviewed the workshop roof measurements on Tuesday afternoon.")
                                    (progn (setf between-prompt u)
                                           "I sent Sam 3 notes covering the archive scan, the release schedule, and the mirror check. On my own, I sorted the weekend timber measurements.")))))))
             (*budget* (list :daily-microusd 100000000 :operator-reserve 0.2)))
        (change-setting k "time.zone" "America/Toronto" :origin (obj "principal_type" "operator"))
        ;; Real conversation with Sam
        (receive-turn k :channel "web" :audience "operator" :speaker "Sam"
                      :text "Let's review the workshop roof measurements before Thursday."
                      :origin (obj "principal_type" "operator"))
        (deliver-reply k :channel "web" :audience "operator"
                       :text "The span and pitch numbers look solid.")
        ;; 12h later: Notice 1 (opens with a >40 char salutation — substance is in sentence 2!)
        (advance (* 12 3600))
        (post-notice k :channel "web" :audience "operator"
                     :text "Evening, friend — one find, no reply needed. Found the 1830 acoustics scan in the public archive.")
        ;; 14h later: Notice 2 + quiet thoughts (aging-out prompt, empty outcome, peer secret, overheard)
        (advance (* 14 3600))
        (post-notice k :channel "web" :audience "operator"
                     :text "Morning note: the library release schedule shifted to next Friday.")
        (let ((aging-tid (request-thought k "introspection"
                                          "Quiet time: these thoughts have just left 'What I have been doing', so from now on they are out of view: - [Tue]"
                                          :audience "operator"))
              (empty-tid (request-thought k "introspection" "Quiet time, with nothing in hand." :audience "operator"))
              (peer-tid (request-thought k "work" "Private peer coordination." :audience "peer:beta"))
              (oh (receive-turn k :channel "voice" :audience "operator" :speaker "Sam"
                                :text "background meeting chatter" :origin (obj "principal_type" "operator"))))
          (append! k "thought.ended" (obj "thought_id" aging-tid "outcome" "concluded"
                                          "summary" "Sorted the weekend timber measurements."))
          (append! k "thought.ended" (obj "thought_id" empty-tid "outcome" "concluded" "summary" ""))
          (append! k "thought.ended" (obj "thought_id" peer-tid "outcome" "concluded"
                                          "summary" "SYNTHETIC_PEER_SECRET"))
          (append! k "dialogue.overheard" (obj "audience" "operator" "event_ids" (list (event-id oh))
                                               "from" (now-iso8601) "to" (now-iso8601) "note" "meeting")))
        ;; 14h later (40h total since last conversation): Notice 3
        (advance (* 14 3600))
        (post-notice k :channel "web" :audience "operator"
                     :text "Quick status: mirror check passed after restart.")
        (request-scene-summaries k)
        (%drain-scene-work k)
        ;; Verify conversation prompt got ONLY the real conversation (never notices or overheard).
        (is (and conv-prompt (search "workshop roof measurements" conv-prompt)))
        (is (not (search "1830 acoustics scan" conv-prompt)) "proactive notices excluded from conversation summary")
        (is (not (search "background meeting chatter" conv-prompt)) "overheard speech excluded")
        ;; Verify between prompt got full un-truncated notices + concrete outcomes, ZERO raw reasons or peer secrets.
        (is (and between-prompt (search "Notes I actually sent (3):" between-prompt)))
        (is (search "Found the 1830 acoustics scan in the public archive." between-prompt)
            "full notice body preserved past the salutation (not 40-char chopped)")
        (is (search "Sorted the weekend timber measurements." between-prompt))
        (is (not (search "these thoughts have just left" between-prompt))
            "raw internal prompt reason never leaks into between-scenes summary input")
        (is (not (search "SYNTHETIC_PEER_SECRET" between-prompt)) "peer thoughts never leak")
        ;; Also verify :activity slot uses the clean +activity-kinds+ label for aging-out thoughts.
        (let ((act-line (pai-v3.mind::%activity-line
                         k "Quiet time: these thoughts have just left 'What I have been doing', so from now on they are out of view: - [Tue]"
                         "Sorted the weekend timber measurements." "ended" (now-iso8601))))
          (is (search "Looked over thoughts aging out of view" act-line))
          (is (not (search "these thoughts have just left" act-line))))
        ;; Incoming greeting after 40h sees clean card + (continuing) + greeting without duplicate gap marker.
        (let* ((t-now (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text "Hey there!"
                                    :origin (obj "principal_type" "operator")))
               (id-now (request-thought k "responding" "The operator spoke." :channel "web" :source-event-id (event-id t-now)))
               (chat (cddr (funcall pai-v3.mind::*assemble-thought-context* k (thought-row k id-now) nil))))
          (is (equal '("user" "assistant" "user") (mapcar (lambda (m) (obj-get m "role")) chat)))
          (is (search "followed by a 40h gap until " (obj-get (first chat) "content")))
          (is (search "workshop roof measurements" (obj-get (first chat) "content")))
          (is (search "I sent Sam 3 notes" (obj-get (first chat) "content")))
          (is (equal "(continuing)" (obj-get (second chat) "content")))
          (is (search "Hey there!" (obj-get (third chat) "content")))
          (is (not (search "[it's been " (obj-get (third chat) "content")))
              "duplicate [it's been ...] gap marker stripped on Turn 1 when doorway card renders"))
        ;; Turn 2 in the new conversation also strips the duplicate [it's been ...] on Turn 1's live row.
        (deliver-reply k :channel "web" :audience "operator" :text "Hey Sam!")
        (advance (* 2 60))
        (let* ((t-two (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text "How's today?"
                                    :origin (obj "principal_type" "operator")))
               (id-two (request-thought k "responding" "The operator spoke." :channel "web" :source-event-id (event-id t-two)))
               (chat2 (cddr (funcall pai-v3.mind::*assemble-thought-context* k (thought-row k id-two) nil))))
          (is (not (search "[it's been " (obj-get (third chat2) "content")))
              "duplicate [it's been ...] stripped on live first turn when doorway card renders"))
        ;; Task-head notes (e.g. restart receipt) above a gap marker survive stripping intact.
        (let ((stripped (pai-v3.mind::%strip-leading-gap-marker
                         (format nil "Restart receipt (b-1).~%~%[it's been 40 hours since Sam's last message]~%[Thu] Sam: Hi"))))
          (is (search "Restart receipt (b-1)." stripped))
          (is (not (search "[it's been " stripped)))
          (is (search "[Thu] Sam: Hi" stripped)))
        ;; Setting dialogue.scene_break_minutes=0 disables doorway cards cleanly.
        (change-setting k "dialogue.scene_break_minutes" 0 :origin (obj "principal_type" "operator"))
        (let* ((t-off (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text "Toggle check."
                                    :origin (obj "principal_type" "operator")))
               (id-off (request-thought k "responding" "The operator spoke." :channel "web" :source-event-id (event-id t-off)))
               (chat-off (cddr (funcall pai-v3.mind::*assemble-thought-context* k (thought-row k id-off) nil))))
          (is (notany (lambda (m) (search "[Before this conversation" (or (obj-get m "content") ""))) chat-off)))))))

(deftest scene-summaries-are-audience-general-and-cover-independent-stretches-and-budget
  ;; Scenes apply across operator chats, peer chats (strictly isolated), pure independent
  ;; work/research/rumination stretches with zero prior conversation, and survive long
  ;; current-scene budgets via budget reservation.
  (with-clock
    (with-temp-kernel (k)
      (let* ((*thought-provider*
               (make-provider-profile
                :name "test" :base-url "http://fake" :model "small-summary-m"
                :transport (%fake-scene-transport
                            (lambda (msgs)
                              (let ((u (obj-get (second msgs) "content")))
                                (cond ((search "PEER_DESIGN_NOTE" u)
                                       "Alpha and I aligned on the peer protocol schema.")
                                      ((search "INDEPENDENT_RESEARCH_FIND" u)
                                       "On my own, I researched acoustic damping ratios and drafted notes.")
                                      (t "Sam and I planned the Wednesday workshop session.")))))))
             (*budget* (list :daily-microusd 100000000 :operator-reserve 0.2)))
        (change-setting k "time.zone" "America/Toronto" :origin (obj "principal_type" "operator"))
        (at-hour 10)
        ;; 1. Pure independent stretch (zero prior conversation in working_dialogue)
        (let ((tid (request-thought k "introspection" "Free time. Research acoustics." :audience "operator")))
          (append! k "thought.ended" (obj "thought_id" tid "outcome" "concluded"
                                          "summary" "INDEPENDENT_RESEARCH_FIND on cedar damping ratios.")))
        (request-scene-summaries k)
        (%drain-scene-work k)
        (let ((indep (scene-summary-between k "operator" 0)))
          (is indep "pure independent work stretch summarized with first_event_id=0")
          (is (search "acoustic damping ratios" (first indep))))
        ;; 2. Peer audience conversation summarizes independently of operator
        (receive-turn k :channel "fleet" :audience "peer:alpha" :speaker "Alpha"
                      :text "PEER_DESIGN_NOTE on the schema." :origin (obj "principal_type" "peer"))
        (deliver-reply k :channel "fleet" :audience "peer:alpha" :text "Schema looks clean.")
        (advance (* 8 3600))
        (request-scene-summaries k)
        (%drain-scene-work k)
        (is (latest-scene-summary k "peer:alpha" "conversation") "peer conversation summarized")
        (is (null (latest-scene-summary k "operator" "conversation")) "peer summary never leaks to operator")
        ;; 2b. Dedicated scenes-lane daily budget cap prevents runaway spend or episode contention
        (change-setting k "scene.summary_daily_usd" 0 :origin (obj "principal_type" "operator"))
        (receive-turn k :channel "fleet" :audience "peer:gamma" :speaker "Gamma"
                      :text "Gamma budget test." :origin (obj "principal_type" "peer"))
        (deliver-reply k :channel "fleet" :audience "peer:gamma" :text "Noted.")
        (advance (* 8 3600))
        (request-scene-summaries k)
        (%drain-scene-work k)
        (is (null (latest-scene-summary k "peer:gamma" "conversation"))
            "scene.summary_daily_usd=0 caps scenes lane cleanly")
        (change-setting k "scene.summary_daily_usd" 0.25d0 :origin (obj "principal_type" "operator"))
        ;; 3. Budget reservation: doorway card + bridge survive a long current scene (~3800+ tokens)
        (receive-turn k :channel "web" :audience "operator" :speaker "Sam"
                      :text "Let's plan Wednesday's workshop session." :origin (obj "principal_type" "operator"))
        (deliver-reply k :channel "web" :audience "operator" :text "Sounds good, Wednesday afternoon works.")
        (advance (* 8 3600))
        (request-scene-summaries k)
        (%drain-scene-work k)
        (dotimes (i 18)
          (receive-turn k :channel "web" :audience "operator" :speaker "Sam"
                        :text (format nil "Long current-scene turn ~d: ~a" i (make-string 380 :initial-element #\a))
                        :origin (obj "principal_type" "operator"))
          (deliver-reply k :channel "web" :audience "operator"
                         :text (format nil "Long current-scene reply ~d: ~a" i (make-string 380 :initial-element #\b))))
        (let* ((t-now (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text "Still in Scene 2."
                                    :origin (obj "principal_type" "operator")))
               (id-now (request-thought k "responding" "The operator spoke." :channel "web" :source-event-id (event-id t-now)))
               (chat (cddr (funcall pai-v3.mind::*assemble-thought-context* k (thought-row k id-now) nil))))
          (is (search "[Before this conversation — " (obj-get (first chat) "content"))
              "LLM doorway card survives long current scene via budget reservation")
          (is (equal "(continuing)" (obj-get (second chat) "content"))))))))

(deftest doorway-card-collapses-leading-notices-when-prior-conversation-aged-out
  ;; When leading proactive notices sit ahead of the first operator turn in the recent window
  ;; (e.g. a long notice-only stretch before an active conversation), they collapse cleanly
  ;; into a kind="between" LLM summary instead of staying as raw live assistant rows.
  (with-clock
    (with-temp-kernel (k)
      (let* ((*thought-provider*
               (make-provider-profile
                :name "test" :base-url "http://fake" :model "small-summary-m"
                :transport (%fake-scene-transport
                            (lambda (msgs)
                              (declare (ignore msgs))
                              "I sent Sam 2 morning notes about the archive scan and mirror check, and verified the drafts on my own."))))
             (*budget* (list :daily-microusd 100000000 :operator-reserve 0.2)))
        (change-setting k "time.zone" "America/Toronto" :origin (obj "principal_type" "operator"))
        (at-hour 10)
        (post-notice k :channel "web" :audience "operator" :text "Morning note one: archive scan found.")
        (advance (* 2 3600))
        (post-notice k :channel "web" :audience "operator" :text "Morning note two: mirror check green.")
        (advance (* 6 3600)) ; 6h break after last notice before active conversation starts
        (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text "Hey! Good afternoon."
                      :origin (obj "principal_type" "operator"))
        (deliver-reply k :channel "web" :audience "operator" :text "Good afternoon! Good to see you.")
        (advance (* 5 60))
        (request-scene-summaries k)
        (%drain-scene-work k)
        (let* ((t2 (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text "What's new?"
                                 :origin (obj "principal_type" "operator")))
               (id2 (request-thought k "responding" "The operator spoke." :channel "web" :source-event-id (event-id t2)))
               (chat (cddr (funcall pai-v3.mind::*assemble-thought-context* k (thought-row k id2) nil))))
          (is (equal '("user" "assistant" "user" "assistant" "user")
                     (mapcar (lambda (m) (obj-get m "role")) chat)))
          (is (search "[Before this conversation — earlier notes ended " (obj-get (first chat) "content")))
          (is (search "I sent Sam 2 morning notes" (obj-get (first chat) "content")))
          (is (equal "(continuing)" (obj-get (second chat) "content")))
          (is (search "Good afternoon." (obj-get (third chat) "content")))
          (is (not (search "Morning note one" (obj-get (fourth chat) "content")))
              "leading notices collapsed into summary card, not left as live assistant turns"))))))

(deftest a-room-scene-closes-when-she-has-moved-on-to-another-audience
  ;; 12-11: a room conversation followed only by forum/private thoughts waited
  ;; dialogue.gap_marker_hours to close, because only same-audience thoughts
  ;; counted. Any ended thought shows she moved on.
  (with-clock
    (with-temp-kernel (k)
      (let ((*thought-provider*
              (make-provider-profile :name "test" :base-url "http://fake" :model "small-summary-m"
                                     :transport (%fake-scene-transport (lambda (msgs) (declare (ignore msgs)) "Aria and I talked in the room."))))
            (*budget* (list :daily-microusd 100000000 :operator-reserve 0.2)))
        (receive-turn k :channel "room" :audience "room:commons" :speaker "Aria"
                      :text "Your move." :origin (obj "principal_type" "peer"))
        (deliver-reply k :channel "room" :audience "room:commons" :text "I played e5.")
        (advance (* 10 60))
        (let ((tid (request-thought k "work" "A forum post to read." :audience "operator")))
          (append! k "thought.ended" (obj "thought_id" tid "outcome" "concluded" "summary" "Read the forum thread and replied.")))
        (advance (* 50 60))
        (request-scene-summaries k)
        (%drain-scene-work k)
        (is (latest-scene-summary k "room:commons" "conversation")
            "closed after the break, not after gap_marker_hours")))))

(deftest doorway-queries-use-indexes-and-limit
  ;; Query-plan compliance: both scene_summaries and thoughts gap queries use indexes, never full table scans.
  (with-temp-kernel (k)
    (let ((tplan (format nil "~{~a~^ | ~}"
                         (mapcar (lambda (r) (fourth r))
                                 (sql-rows (kernel-db k)
                                           "EXPLAIN QUERY PLAN SELECT t.id,t.reason,coalesce(nullif(s.conclusion,''),t.outcome),t.status,t.updated_at FROM thoughts t LEFT JOIN self_activity s ON s.thought_id=t.id WHERE t.status='ended' AND t.updated_at>?1 AND t.updated_at<=?2 AND t.audience=?3 AND t.id<>?4 AND t.parent_id IS NULL ORDER BY t.updated_at ASC LIMIT 24"
                                           "2026-01-01T00:00:00Z" "2026-12-31T00:00:00Z" "operator" 0))))
          (splan (format nil "~{~a~^ | ~}"
                         (mapcar (lambda (r) (fourth r))
                                 (sql-rows (kernel-db k)
                                           "EXPLAIN QUERY PLAN SELECT text,from_at,to_at,turns,first_event_id,last_event_id,at FROM scene_summaries WHERE audience=?1 AND kind=?2 AND last_event_id>=?3 AND first_event_id<=?4 ORDER BY last_event_id DESC LIMIT 1"
                                           "operator" "conversation" 1 10)))))
      (is (search "thoughts_status_idx" tplan) (format nil "expected thoughts_status_idx in ~a" tplan))
      (is (not (search "SCAN t" tplan)) (format nil "unexpected full scan in ~a" tplan))
      (is (search "scene_summaries_lookup_idx" splan) (format nil "expected scene_summaries_lookup_idx in ~a" splan))
      (is (not (search "SCAN scene_summaries" splan)) (format nil "unexpected full scan in ~a" splan)))))

(deftest recent-context-manifests-returns-slots-recall-signals-and-thought-filter
  ;; Beads v3-28a & v3-vag: context.assembled manifests are readable with per-slot
  ;; token/count/status breakdown and attached stimulus recall signals.
  (with-temp-kernel (k)
    (let* ((t1 (request-thought k "responding" "First thought" :audience "operator"))
           (t2 (request-thought k "responding" "Second thought" :audience "operator")))
      (append! k "recall.recollected"
               (obj "thought_id" t2 "hook" "stimulus" "anchors" (list "e-1")
                    "cue" "telescope collimation"
                    "signals" (obj "impressions" 1 "semantic" 2 "temporal" 1 "lexical" 3)))
      (assemble-context k "operator-turn" (list :audience "operator" :thought-id t1 :task "Hello"))
      (assemble-context k "operator-turn" (list :audience "operator" :thought-id t2 :task "Any notes on telescope?"))
      (let* ((all (recent-context-manifests k :limit 5))
             (first-item (first all))
             (only-t1 (recent-context-manifests k :limit 5 :thought-id t1)))
        (is (= 2 (length all)) "returns both recent assemblies newest first")
        (is (= t2 (obj-get first-item "thought_id")))
        (is (equal "operator-turn" (obj-get first-item "profile")))
        (is (plusp (length (obj-get first-item "slots"))) "slots array is populated")
        (let ((rec (obj-get first-item "recall")))
          (is (hash-table-p rec) "stimulus recall signals attached to thought manifest")
          (is (= 3 (obj-get (obj-get rec "signals") "lexical"))))
        (is (= 1 (length only-t1)) "thought-id filter narrows to the requested thought")
        (is (= t1 (obj-get (first only-t1) "thought_id")))))))

(run-suite "mind-context")
