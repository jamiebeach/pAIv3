(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)

;;; System-1 Embodied Agency tests (bead v3-uoe).

(defun %mock-embodied-profile (action &key target (posture "sitting"))
  (make-provider-profile
   :name "mock-jev" :base-url "http://fake-jev/v1" :model "jev-test"
   :transport (lambda (url headers body &key stream-fn timeout)
                (declare (ignore url headers body stream-fn timeout))
                (values 200 nil
                        (json-encode
                         (obj "usage" (obj "input_tokens" 200 "output_tokens" 20 "cost" 0.00003)
                              "answers"
                              (obj "action" (obj "choice" action)
                                   "target_spot" (obj "choice" (or target "couch"))
                                   "posture" (obj "choice" posture))))))))

(deftest embodied-mid-conversation-guard-and-circadian-interval
  (with-temp-kernel (k :agent-id "embodied-guard-test")
    (is (= 300 (pai-v3.mind::%embodied-interval k 14)) "daytime interval is 5 min (300s)")
    (is (= 1800 (pai-v3.mind::%embodied-interval k 2)) "late-night interval is 30 min (1800s)")
    (is (= 1800 (pai-v3.mind::%embodied-interval k 23)) "23:00 uses late-night interval")
    (is (pai-v3.mind::%embodied-idle-ok-p k) "idle kernel passes guard")
    ;; Active thought blocks embodied tick.
    (let ((tid (request-thought k "responding" "chatting" :audience "operator")))
      (is (null (pai-v3.mind::%embodied-idle-ok-p k)) "queued/running thought blocks embodied tick")
      (append! k "thought.ended" (obj "thought_id" tid "outcome" "done" "summary" "done")))
    ;; Recent room conversation blocks embodied tick within quiet.grace_seconds.
    (receive-turn k :channel "room" :audience +shared-room-audience+ :speaker "Operator"
                    :text "SYNTHETIC active room chat" :origin (obj "principal_type" "operator"))
    (is (null (pai-v3.mind::%embodied-idle-ok-p k)) "recent room turn blocks embodied tick")))

(deftest embodied-move-to-spot-updates-body-without-queuing-llm-thought
  (with-temp-kernel (k :agent-id "embodied-move-test")
    (let ((pai-v3.mind::*decision-profile* (%mock-embodied-profile "move_to_spot" :target "couch" :posture "sitting"))
          (*room-state-fn* (lambda (kern)
                             (declare (ignore kern))
                             (obj "you_are_here" t "room" "the shared room" "present" '() "pins" '() "notes" '()))))
      (set-body-pose k :place +shared-room-place+ :spot "doorway" :posture "standing")
      (remhash (kernel-agent-id k) pai-v3.mind::*embodied-last-tick*)
      (let ((action (embodied-tick k :force t)))
        (is (eq :move-to-spot action) "System-1 move_to_spot ran")
        (let ((b (body-now k)))
          (is (equal "couch" (obj-get b "spot")) "body moved to couch")
          (is (equal "sitting" (obj-get b "posture")) "body sat down on couch"))
        (is (null (sql-value (kernel-db k) "SELECT 1 FROM thoughts LIMIT 1"))
            "zero System-2 LLM thoughts queued for ordinary posture/spot move")))))

(deftest embodied-changed-landmark-walks-over-and-queues-low-priority-nudge
  (with-temp-kernel (k :agent-id "embodied-nudge-test")
    (let ((op (obj "principal_type" "operator"))
          (pai-v3.mind::*decision-profile* (%mock-embodied-profile "check_changed_landmark" :posture "standing"))
          (*room-state-fn* (lambda (kern)
                             (declare (ignore kern))
                             (obj "you_are_here" t "room" "the shared room" "present" '()
                                  "pins" (list (obj "pin_id" "p-1" "caption" "New morning note"
                                                    "pinned_at" "2026-12-09T12:00:00Z"))
                                  "notes" '()))))
      (change-setting k "loop.enabled" t :origin op :reason "test")
      (set-body-pose k :place +shared-room-place+ :spot "window" :posture "standing")
      (remhash (kernel-agent-id k) pai-v3.mind::*embodied-last-tick*)
      (let ((action (embodied-tick k :force t)))
        (is (eq :check-changed-landmark action))
        (is (equal "bulletin_board" (obj-get (body-now k) "spot")) "walked to changed bulletin_board")
        (is (not (null (bus-by-observation-id k "nudge:commons:bulletin_board")))
            "queued low-priority place_nudge percept on the bus"))
      ;; A second tick with the SAME pin timestamp must NOT re-offer check_changed_landmark.
      (let ((action2 (embodied-tick k :force t)))
        (is (eq :stay-as-is action2) "same pin timestamp is not nudged repeatedly")))))


(deftest embodied-questions-are-in-the-decisions-api-shape
  ;; 2026-12-09: "choose"/"options" was answered HTTP 400 on every tick.
  (let ((qs (pai-v3.mind::%embodied-questions '("centre" "window" "couch") "centre" t)))
    (maphash (lambda (k q)
               (is (equal "choice" (obj-get q "type")) (format nil "~a is a choice question" k))
               (is (hash-table-p (obj-get q "criteria")) (format nil "~a names its labels in criteria" k))
               (is (null (obj-get q "options")) (format nil "~a sends no options key" k)))
             qs)
    (is (gethash "check_changed_landmark" (obj-get (obj-get qs "action") "criteria")) "the landmark option is offered when something changed")))

(run-suite "mind-embodied")
