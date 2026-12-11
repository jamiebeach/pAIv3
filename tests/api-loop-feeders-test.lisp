(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)

;;; One-loop Next 1 edge feeders tests (bookmarks, chat, quiet-time).
;;; Includes Kimi's combined preemption -> answer -> auto-resume acceptance flow.

(defun %enable-loop-setting (k key val)
  (change-setting k key val :origin (obj "principal_type" "operator" "principal_id" "op")))

(deftest chat-feeder-starts-operator-reply-when-loop-chat-is-on
  (with-temp-kernel (k :agent-id "feeder-chat-test")
    (stream-reset k)
    (attention-reset-settled k)
    (%enable-loop-setting k "loop.chat" t)
    ;; Initialize loop cursor before the turn arrives.
    (pai-v3.api::loop-pass k)
    (let* ((turn (receive-turn k :channel "web" :audience "operator" :speaker "Op"
                                 :text "Hello from direct chat"
                                 :origin (obj "principal_type" "operator" "principal_id" "op"
                                              "channel" "web")))
           (tid-src (event-id turn)))
      (pai-v3.api::loop-pass k)
      (let ((rows (sql-rows (kernel-db k)
                            "SELECT id,origin,channel,source_event_id FROM thoughts WHERE audience='operator' ORDER BY id DESC LIMIT 5")))
        (is (= 1 (length rows)) "loop-pass starts exactly one responding thought for direct chat")
        (is (equal "responding" (second (first rows))))
        (is (equal "web" (third (first rows))))
        (is (= tid-src (fourth (first rows))) "source_event_id matches operator turn")))))

(deftest bookmarks-feeder-resumes-paused-focus-and-marks-resumed
  (with-temp-kernel (k :agent-id "feeder-bm-test")
    (stream-reset k)
    (attention-reset-settled k)
    (%enable-loop-setting k "loop.bookmarks" t)
    (let* ((p (make-focus-policy :name "quiet-think" :priority 40 :preemption-policy :allow))
           (c (make-focus-candidate :id "bg-1" :policy-ref "quiet-think" :resume-ref "work:77")))
      (stream-start k c p :thought-id 1234 :intent "Revising draft section 2" :now 5000)
      (stream-request-preempt k "outranked-by:chat-reply" :now 5001)
      (stream-ack-preempt k :thought-id 1234 :partial-result "Outline complete" :now 5002)
      (is (= 1 (length (stream-paused-bookmarks k))) "paused bookmark recorded in ledger")
      (pai-v3.api::loop-pass k)
      (is (null (stream-paused-bookmarks k)) "bookmarks feeder marks bookmark resumed")
      (let ((rows (sql-rows (kernel-db k)
                            "SELECT origin,reason FROM thoughts WHERE audience='operator' ORDER BY id DESC LIMIT 5")))
        (is (= 1 (length rows)) "resumption thought started")
        (is (search "Revising draft section 2" (second (first rows)))
            "resumption prompt carries original intent")
        (is (search "Outline complete" (second (first rows)))
            "resumption prompt carries partial progress")))))

(deftest kimi-combined-preempt-answer-and-auto-resume-on-one-stream
  (with-temp-kernel (k :agent-id "feeder-kimi-test")
    (stream-reset k)
    (attention-reset-settled k)
    (%enable-loop-setting k "loop.stream" t)
    (%enable-loop-setting k "loop.chat" t)
    (%enable-loop-setting k "loop.bookmarks" t)
    (%enable-loop-setting k "loop.quiet" t)
    ;; Initialize loop cursor.
    (pai-v3.api::loop-pass k)
    ;; 1. Background work (priority 40) is running on the single stream.
    (let* ((tid-bg (request-thought k "introspection" "Drafting analysis" :audience "operator"))
           (pol-bg (find-focus-policy "quiet-think"))
           (cand-bg (make-focus-candidate :id "work-99" :policy-ref "quiet-think" :resume-ref "work:99")))
      (stream-start k cand-bg pol-bg :thought-id tid-bg :intent "Drafting analysis" :now (now))
      ;; 2. Operator interrupts via direct chat (priority 95).
      (receive-turn k :channel "web" :audience "operator" :speaker "Op"
                      :text "Quick question right now"
                      :origin (obj "principal_type" "operator" "principal_id" "op" "channel" "web"))
      ;; 3. Loop pass requests safe preemption (does NOT spawn parallel thought yet).
      (pai-v3.api::loop-pass k)
      (is (eq :preempting (stream-focus-state (stream-current k)))
          "operator turn requests safe preemption of background work")
      (is (= 0 (sql-value (kernel-db k)
                          "SELECT count(*) FROM thoughts WHERE audience='operator' AND origin='responding' LIMIT 1"))
          "no parallel responding thought spawned before safe step-boundary stop")
      ;; 4. Background thought hits its step boundary: parks cleanly & writes thought.paused.
      (pai-v3.mind::think-step k (list :entity (princ-to-string tid-bg)))
      (is (equal "parked" (getf (thought-row k tid-bg) :status))
          "background work parked cleanly at step boundary")
      (is (= 1 (length (stream-paused-bookmarks k)))
          "durable thought.paused bookmark written to ledger")
      ;; 5. Next loop pass starts the operator's chat-reply thought on the stream.
      (pai-v3.api::loop-pass k)
      (let* ((chat-tid (sql-value (kernel-db k)
                                  "SELECT id FROM thoughts WHERE audience='operator' AND origin='responding' ORDER BY id DESC LIMIT 1")))
        (is (integerp chat-tid) "operator chat-reply thought started after safe preemption")
        (is (eql chat-tid (stream-focus-thought-id (stream-current k)))
            "operator chat-reply holds the single stream")
        ;; 6. Operator chat-reply concludes -> stream releases.
        (pai-v3.mind::conclude k (thought-row k chat-tid) "thought.ended"
                               (obj "outcome" "replied" "summary" "Answered.") "Answered.")
        (is (null (stream-current k)) "stream released when operator reply ended")
        ;; 7. During quiet.grace_seconds, bookmark waits; once grace passes, it auto-resumes!
        (%enable-loop-setting k "quiet.grace_seconds" 0)
        (pai-v3.api::loop-pass k)
        (is (null (stream-paused-bookmarks k))
            "paused bookmark marked resumed on auto-resume")
        (let ((resumed-reason
                (sql-value (kernel-db k)
                           "SELECT reason FROM thoughts WHERE audience='operator' AND origin='introspection' AND id>?1 ORDER BY id DESC LIMIT 1"
                           chat-tid)))
          (is (and (stringp resumed-reason) (search "Drafting analysis" resumed-reason))
              "auto-resumed thought carries the paused focus's intent"))))))

(deftest master-loop-enabled-and-event-feeders-route-through-bus
  (with-temp-kernel (k :agent-id "feeders-events-test")
    (let ((op (obj "principal_type" "operator")))
      (setf (gethash (kernel-agent-id k) pai-v3.api::*loop-cursor*) 0)
      (change-setting k "loop.enabled" t :origin op :reason "test")
      (is (pai-v3.api::loop-owns-p k "room") "loop.enabled turns on room")
      (is (pai-v3.api::loop-owns-p k "chat") "loop.enabled turns on chat")
      (is (pai-v3.api::loop-owns-p k "quiet") "loop.enabled turns on quiet")
      (is (pai-v3.api::loop-owns-p k "events") "loop.enabled turns on events")
      (is (pai-v3.mind:loop-context-enabled-p k) "loop.enabled turns on loop-context")
      ;; Publish a due schedule and two sibling forum posts on the same thread.
      (pai-v3.mind:queue-loop-event k "forum" "posted"
                                    :observation-id "forum:m1" :place "forum" :source-tier "household"
                                    :origin "work" :audience "operator"
                                    :reason "SYNTHETIC forum post 1" :coalesce-key "forum:th-1")
      (pai-v3.mind:queue-loop-event k "forum" "posted"
                                    :observation-id "forum:m2" :place "forum" :source-tier "household"
                                    :origin "work" :audience "operator"
                                    :reason "SYNTHETIC forum post 2" :coalesce-key "forum:th-1")
      (pai-v3.mind:queue-loop-event k "schedule" "due"
                                    :observation-id "schedule:s1" :place "schedule" :source-tier "household"
                                    :origin "noticing" :audience "operator"
                                    :reason "SYNTHETIC morning reminder")
      (pai-v3.api::loop-pass k)
      ;; Schedule (pri 75) wins before forum (pri 60) on the first pass.
      (let ((first-reason (sql-value (kernel-db k) "SELECT reason FROM thoughts ORDER BY id DESC LIMIT 1")))
        (is (search "SYNTHETIC morning reminder" first-reason) "schedule-due wins over forum-work"))
      ;; Complete the schedule thought and run a second pass: forum post runs and absorbs sibling.
      (let ((tid (sql-value (kernel-db k) "SELECT id FROM thoughts ORDER BY id DESC LIMIT 1")))
        (append! k "thought.ended" (obj "thought_id" tid "outcome" "done" "summary" "done"))
        (pai-v3.mind:stream-reset k))
      (pai-v3.api::loop-pass k)
      (let ((second-reason (sql-value (kernel-db k) "SELECT reason FROM thoughts ORDER BY id DESC LIMIT 1"))
            (pending (pai-v3.mind:situation-pending k)))
        (is (search "SYNTHETIC forum post" second-reason) "forum-work runs on next pass")
        (is (notany (lambda (it) (search "forum:m" (or (obj-get it "ref") ""))) pending)
            "sibling forum posts on the same thread coalesce and are absorbed")))))

(deftest a-room-plugin-line-goes-through-the-loop
  (with-temp-kernel (k :agent-id "feeders-plugin-test")
    (let ((op (obj "principal_type" "operator")))
      (setf (gethash (kernel-agent-id k) pai-v3.api::*loop-cursor*) 0)
      (change-setting k "loop.enabled" t :origin op :reason "test")
      (pai-v3.api::%room-plugin-heard k (obj "kind" "plugin" "plugin" "chess" "tag" "move" "text" "SYNTHETIC Aria played e5."))
      (is (null (sql-value (kernel-db k) "SELECT 1 FROM thoughts LIMIT 1")) "no thought starts on arrival")
      (pai-v3.api::loop-pass k)
      (is (search "SYNTHETIC Aria played e5" (or (sql-value (kernel-db k) "SELECT reason FROM thoughts ORDER BY id DESC LIMIT 1") ""))
          "the loop starts it on its pass"))))

(run-suite "api-loop-feeders")
