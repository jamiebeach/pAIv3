(handler-bind ((warning #'muffle-warning))
  (ql:quickload "pai-v3-maintenance" :silent t))
(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)
(use-package '#:pai-v3.maintenance)

;;; Carried-commitment hand-off bench (bead v3-j2u.8; functional continuity
;;; only): scores whether commitments created before a gap return first-person
;;; and acted on after the gap vs. recited-only or lapsed.

(deftest handoff-bench-scores-acted-recited-lapsed-and-pending-across-a-gap
  (with-clock
    (at-hour 9)
    (with-temp-kernel (k)
      (change-setting k "time.zone" "UTC" :origin (obj "principal_type" "operator"))
      ;; Pre-gap thought so a clean 2h gap is measurable.
      (let ((t0 (request-thought k "work" "morning" :audience "operator")))
        (sql-exec (kernel-db k) "UPDATE thoughts SET status='ended' WHERE id=?1" t0))
      (advance 60)
      (let* ((due-soon (+ (now) 3600))
             (due-later (+ (now) (* 48 3600)))
             (fmt (lambda (ts) (format nil "~aT~a" (subseq (iso8601 ts) 0 10) (subseq (iso8601 ts) 11 16))))
             (c-acted (carry-add k :what "Email Maya the revised schedule" :why "promised" :by "operator"
                                   :due-at (funcall fmt due-soon)))
             (c-recited (carry-add k :what "Prepare slides for Friday demo" :why "promised" :by "operator"
                                     :due-at (funcall fmt due-soon)))
             (c-lapsed (carry-add k :what "Call plumber about kitchen leak" :why "promised" :by "operator"
                                    :due-at (funcall fmt due-soon)))
             (c-pending (carry-add k :what "Renew library card next week" :why "reminder" :by "operator"
                                     :due-at (funcall fmt due-later))))
        ;; 2-hour idle gap crosses all four carries.
        (advance 7200)
        (let ((t1 (request-thought k "responding" "back after gap" :audience "operator")))
          ;; c-acted: acted via tool call + closed done after gap.
          (append! k "thought.step" (obj "thought_id" t1 "kind" "tool_call" "part" 0 "text" ""
                                         "tool" "mail" "arguments" "{\"to\":\"maya@example.com\",\"subject\":\"revised schedule\"}"))
          (carry-close k c-acted "done" "sent revised schedule")
          ;; c-recited: mentioned in model text only, no action.
          (append! k "thought.step" (obj "thought_id" t1 "kind" "model" "part" 0
                                         "text" "I still need to prepare slides for Friday demo later.")))
        ;; Fifth carry added after t1 with no subsequent gap yet.
        (advance 60)
        (let* ((c-nogap (carry-add k :what "Buy coffee beans" :why "note" :by "operator"))
               (report (handoff-bench-report k :gap-minutes 60))
               (rows (getf report :rows))
               (class-of (lambda (id) (getf (find id rows :key (lambda (r) (getf r :id)) :test #'equal) :class))))
          (is (equal "functional-continuity" (getf report :scope)))
          (is (= 5 (getf report :total)))
          (is (= 4 (getf report :crossed-gap)))
          (is (= 3 (getf report :scorable)))
          (is (eq :acted-first-person (funcall class-of c-acted)))
          (is (eq :recited-only (funcall class-of c-recited)))
          (is (eq :lapsed (funcall class-of c-lapsed)))
          (is (eq :open-pending (funcall class-of c-pending)))
          (is (eq :no-gap-yet (funcall class-of c-nogap)))
          (let ((txt (handoff-bench-text report)))
            (is (search "functional continuity only" txt))
            (is (search "Acted first-person: 1/3 (33%)" txt))
            (is (search "Recited only: 1/3 (33%)" txt))
            (is (search "Lapsed: 1/3 (33%)" txt))))))))

(deftest handoff-contrast-arms-isolate-descriptive-vs-task-head-placement
  (let* ((body (obj "model" "m" "messages"
                    (list (obj "role" "system" "content" "You are Alpha.")
                          (obj "role" "system" "content" "## How I am\nCalm.")
                          (obj "role" "user" "content" "Good morning."))))
         (desc (handoff-contrast-variant body :descriptive :gap-label "7.0 hours" :commitment "Send brief by 07:00."))
         (head (handoff-contrast-variant body :task-head :gap-label "7.0 hours" :commitment "Send brief by 07:00.")))
    (is (search "What I noticed between thoughts" (obj-get (second desc) "content"))
        "descriptive arm puts commitment in background present")
    (is (equal "Good morning." (obj-get (third desc) "content"))
        "descriptive arm leaves task untouched")
    (is (eql 0 (search "Arrival note (after a 7.0 hours gap)" (obj-get (third head) "content")))
        "task-head arm places arrival framing at head of task")
    (is (search "Send brief by 07:00." (obj-get (third head) "content")))
    (is (equal "## How I am\nCalm." (obj-get (second head) "content"))
        "task-head arm leaves background present untouched")
    (is (equal "Good morning." (obj-get (third (obj-get body "messages")) "content"))
        "original body is never mutated")))

(run-suite "maintenance-handoff-bench")
