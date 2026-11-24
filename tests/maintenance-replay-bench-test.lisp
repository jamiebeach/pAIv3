(handler-bind ((warning #'muffle-warning))
  (ql:quickload "pai-v3-maintenance" :silent t))
(in-package #:pai-v3.test)
(use-package '#:pai-v3.maintenance)

;;; The replay bench (bead v3-j2u.5): each arm changes exactly one thing about
;;; the stream section of a captured request, and nothing else.

(defun %bench-body ()
  (obj "model" "m" "messages"
       (list (obj "role" "system" "content" "You are Beta.")
             (obj "role" "system" "content"
                  (format nil "## The operator's day~%Busy.~%~%## What I noticed between thoughts~%Thu 09:00: noticed 3. Set aside: 3 routine items.~%Thu 06:00: noticed 1 as the day started. Brought to mind: Dentist moved.~%~%## How I am~%Calm."))
             (obj "role" "user" "content" "Think."))))

(defun %bench-now (arm) (obj-get (second (bench-variant (%bench-body) arm)) "content"))

(deftest the-bench-arms-change-one-thing-each
  (let ((body (%bench-body)))
    (is (bench-case-p body) "a first step with a row naming nothing qualifies")
    (is (not (bench-case-p (obj "messages" (append (obj-get body "messages") (list (obj "role" "assistant" "content" "x"))))))
        "a later step does not")
    (is (equal (%bench-now :control) (obj-get (second (obj-get body "messages")) "content")) "control is as sent")
    (is (and (not (search "3 routine items" (%bench-now :removed))) (search "Dentist moved" (%bench-now :removed))
             (search "## How I am" (%bench-now :removed)))
        "removed leaves out only that row")
    (is (search "Thu 09:00: noticed 3. Set aside: a newsletter" (%bench-now :named)) "named names what was set aside")
    (is (search "Thu 09:00: noticed 3. Brought to mind: Sam" (%bench-now :weighty)) "weighty brings something to mind")
    (is (eql 0 (search "## What I noticed between thoughts" (%bench-now :top))) "top puts the section first")
    (is (search "## The operator's day" (%bench-now :top)))
    (is (search "mine to act on" (%bench-now :heading)) "heading changes the heading")
    (is (search "act on it." (obj-get (first (bench-variant body :instruction)) "content")) "instruction adds to the frame")
    (is (equal (%bench-now :instruction) (obj-get (second (obj-get body "messages")) "content")) "and leaves the present alone")
    (is (search "backup battery" (%bench-now :power)) "power puts the alarm in the row")
    (is (search "doorbell" (%bench-now :doorbell)))
    (is (and (equal (%bench-now :in-task) (obj-get (second (obj-get body "messages")) "content"))
             (eql 0 (search "Sam:" (obj-get (third (bench-variant body :in-task)) "content"))))
        "in-task leaves the section and puts the ask at the head of the task")
    (is (equal "Set aside: 3 routine items." (subseq (obj-get (second (obj-get body "messages")) "content")
                                                     (search "Set aside: 3" (obj-get (second (obj-get body "messages")) "content"))
                                                     (+ (search "Set aside: 3" (obj-get (second (obj-get body "messages")) "content")) 27)))
        "the original is never changed")))

(run-suite "maintenance-replay-bench")
