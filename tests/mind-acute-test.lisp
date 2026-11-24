(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)

;;; Acute delivery (v3-j2u.7): urgency declared by its source, with their consent,
;;; reaching them once: into a running thought at its next tool call, or as a
;;; thought of its own.

(defun acute-row (k key)
  (sql-row (kernel-db k) "SELECT source,via,thought_id FROM acute_items WHERE item_key=?1 LIMIT 1" key))
(defun noticing-count (k)
  (sql-value (kernel-db k) "SELECT count(*) FROM thoughts WHERE origin='noticing' LIMIT 1"))
(defun make-running (k)
  (let ((id (request-thought k "work" "busy with something" :audience "operator")))
    (sql-exec (kernel-db k) "UPDATE thoughts SET status='running' WHERE id=?1" id)
    id))

(deftest only-a-source-they-consent-to-may-break-in
  (with-clock
    (with-temp-kernel (k)
      (is (eq :refused (pai-v3.mind::raise-acute k "watch_for" "w1" "The door opened.")) "watch_for is opt-in")
      (is (null (acute-row k "w1")) "and a refused item is not kept")
      (change-setting k "acute.allowed_sources" (list "operator_urgent" "carried_due" "watch_for") :origin (obj "principal_type" "self"))
      (is (eq :raised (pai-v3.mind::raise-acute k "watch_for" "w1" "The door opened.")) "theirs to consent to"))))

(deftest with-no-thought-running-it-starts-one-at-once
  (with-clock
    (with-temp-kernel (k)
      (let ((before (noticing-count k)))
        (is (eq :raised (pai-v3.mind::raise-acute k "operator_urgent" "u1" "The power is going off at 6.")))
        (is (= (1+ before) (noticing-count k)) "a noticing thought began")
        (is (equal "fallback_thought" (second (acute-row k "u1"))))
        (is (search "The power is going off at 6."
                    (sql-value (kernel-db k) "SELECT reason FROM thoughts WHERE origin='noticing' ORDER BY id DESC LIMIT 1"))
            "with the item at the head of its task")))))

(deftest a-running-thought-hears-it-once-at-its-next-tool-call
  (with-clock
    (with-temp-kernel (k)
      (let* ((id (make-running k)) (before (noticing-count k)))
        (is (eq :raised (pai-v3.mind::raise-acute k "operator_urgent" "u2" "Call the school back.")))
        (is (equal "pending" (second (acute-row k "u2"))) "waiting for the thought's next call")
        (is (= before (noticing-count k)) "no second thought")
        (let ((note (pai-v3.mind::acute-step-note k id "clock" "{}" nil "noon")))
          (is (search "Urgent, the operator marked it so: Call the school back." note)))
        (is (equal (list "step_note" id) (cdr (acute-row k "u2"))))
        (is (null (pai-v3.mind::acute-step-note k id "clock" "{}" nil "noon")) "once only")))))

(deftest repeats-and-floods-are-held-back
  (with-clock
    (with-temp-kernel (k)
      (make-running k)
      (is (eq :raised (pai-v3.mind::raise-acute k "carried_due" "c1" "One.")))
      (is (eq :duplicate (pai-v3.mind::raise-acute k "carried_due" "c1" "One.")) "an item is raised once")
      (pai-v3.mind::raise-acute k "carried_due" "c2" "Two.")
      (pai-v3.mind::raise-acute k "carried_due" "c3" "Three.")
      (is (eq :capped (pai-v3.mind::raise-acute k "carried_due" "c4" "Four.")) "three a source an hour")
      (is (eq :raised (pai-v3.mind::raise-acute k "operator_urgent" "u3" "Other source.")) "the cap is per source")
      (advance 3700)
      (is (eq :raised (pai-v3.mind::raise-acute k "carried_due" "c5" "Five.")) "and per hour"))))

(deftest an-item-the-thought-never-took-up-starts-its-own
  (with-clock
    (with-temp-kernel (k)
      (let ((id (make-running k)))
        (pai-v3.mind::raise-acute k "operator_urgent" "u4" "Reply to Dana today.")
        (advance 60)
        (pai-v3.mind::acute-sweep k)
        (is (equal "pending" (second (acute-row k "u4"))) "a thought is still running; it may yet take it up")
        (sql-exec (kernel-db k) "UPDATE thoughts SET status='ended' WHERE id=?1" id)
        (let ((before (noticing-count k)))
          (pai-v3.mind::acute-sweep k)
          (is (equal "fallback_thought" (second (acute-row k "u4"))) "it ended without a tool call: the item goes on its own")
          (is (= (1+ before) (noticing-count k)))
          (pai-v3.mind::acute-sweep k)
          (is (= (1+ before) (noticing-count k)) "and never twice"))))))

(deftest a-long-running-thought-cannot-hold-it-forever
  (with-clock
    (with-temp-kernel (k)
      (make-running k)
      (pai-v3.mind::raise-acute k "operator_urgent" "u5" "The car is being towed.")
      (advance 700)
      (pai-v3.mind::acute-sweep k)
      (is (equal "fallback_thought" (second (acute-row k "u5")))))))

(deftest a-due-carry-reaches-the-running-thought
  ;; carried_due, the first real source: due while they are busy, it comes to the
  ;; running thought instead of only queuing a thought of its own.
  (with-clock
    (with-temp-kernel (k)
      (change-setting k "time.zone" "UTC" :origin (obj "principal_type" "operator"))
      (let ((at (+ (now) 600)))
        (carry-add k :what "Submit the timesheet" :why "due by 10" :by "operator"
                     :consider-at (format nil "~aT~a" (subseq (iso8601 at) 0 10) (subseq (iso8601 at) 11 16))))
      (let ((id (make-running k)))
        (advance 700)
        (let ((before (noticing-count k)))
          ;; Quiet hours would hold due items back; this is about delivery, so none.
          (change-setting k "notifications.policy" (obj "quiet_hours" (obj "enabled" :false))
                          :origin (obj "principal_type" "operator"))
          (is (not (pai-v3.api::%quiet-now-p k (pai-v3.api::notify-policy k))) "no quiet hours in this test")
          (pai-v3.api::consider-carried k)
          (let ((row (sql-row (kernel-db k) "SELECT source,via FROM acute_items LIMIT 1")))
            (is (equal (list "carried_due" "pending") row) "raised as acute, waiting for the running thought")
            (is (= before (noticing-count k)) "no second thought for it")
            (is (search "Submit the timesheet" (pai-v3.mind::acute-step-note k id "clock" "{}" nil "noon"))
                "the thought hears it at its next call")))))))

(deftest end-of-thought-fallback-fires-immediately-without-waiting-for-sweep
  ;; Rev 2 1.2: if a running thought concludes without making another tool call,
  ;; acute-end-of-thought-fallback starts the noticing thought immediately.
  (with-clock
    (with-temp-kernel (k)
      (let* ((id (make-running k))
             (thought (pai-v3.mind::thought-row k id))
             (before (noticing-count k)))
        (is (eq :raised (pai-v3.mind::raise-acute k "carried_due" "c-eof" "Send the invoice.")))
        (is (equal "pending" (second (acute-row k "c-eof"))))
        (pai-v3.mind::conclude k thought "thought.ended" (obj "outcome" "concluded" "summary" "done") "done")
        (is (equal "fallback_thought" (second (acute-row k "c-eof")))
            "promoted immediately on thought.ended without waiting 45s")
        (is (= (1+ before) (noticing-count k)) "one fallback noticing thought started")))))

(deftest urgent-operator-turn-delivers-via-step-note-or-task-head-with-no-duplicate-noticing
  ;; v3-j2u.7: operator_urgent from POST /api/v2/send uses :defer-fallback t so an
  ;; already-queued responding thought never spawns a duplicate noticing thought.
  (with-clock
    (with-temp-kernel (k)
      (let* ((running-id (make-running k))
             (running-thought (pai-v3.mind::thought-row k running-id))
             (turn (receive-turn k :channel "web" :audience "operator" :speaker "operator" :text "Power out!"))
             (resp-id (request-thought k "responding" "The operator spoke."
                                       :channel "web" :source-event-id (event-id turn)))
             (key (format nil "turn:~a:thought:~a" (event-id turn) resp-id))
             (before (noticing-count k)))
        (is (eq :raised (pai-v3.mind::raise-acute k "operator_urgent" key "Sam: Power out!"
                                                  :audience "operator" :defer-fallback t)))
        ;; Running thought ends without a tool call: queued responding thought owns it, no duplicate noticing thought.
        (pai-v3.mind::conclude k running-thought "thought.ended" (obj "outcome" "concluded" "summary" "done") "done")
        (is (= before (noticing-count k)) "no duplicate noticing thought when responding thought is already queued")
        (is (equal "pending" (second (acute-row k key))) "still pending for the responding thought's task head")
        ;; When the responding thought builds its task head, it consumes the acute item once and stays stable.
        (let* ((resp-thought (pai-v3.mind::thought-row k resp-id))
               (head1 (pai-v3.mind::acute-task-head-note k resp-thought))
               (head2 (pai-v3.mind::acute-task-head-note k resp-thought)))
          (is (search "marked this message urgent" head1) "task head marks urgency")
          (is (equal head1 head2) "task head note is constant across steps of the same thought")
          (is (equal (list "task_head" resp-id) (cdr (acute-row k key))) "recorded delivered via task_head"))))))

(deftest watch-for-is-exempt-from-hourly-cap-when-opted-in
  (with-clock
    (with-temp-kernel (k)
      (make-running k)
      (change-setting k "acute.allowed_sources" (list "operator_urgent" "carried_due" "watch_for")
                      :origin (obj "principal_type" "self"))
      (dotimes (i 5)
        (is (eq :raised (pai-v3.mind::raise-acute k "watch_for" (format nil "wf-~d" i) "Watched change."))
            "watch_for is exempt from the 3/hr cap when opted in")))))

(run-suite "mind-acute")
