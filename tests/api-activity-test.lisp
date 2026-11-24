(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)
(use-package '#:pai-v3.api)

;;; An activity underway (v3-baw.8 step 2; docs/design/activity-underway.md).

(defun act (k args &optional thought)
  (funcall (pai-v3.mind::tool-run (gethash "activity" pai-v3.mind::*tools*)) k thought args))

(deftest an-activity-is-their-present-until-it-ends
  (with-clock
    (with-temp-kernel (k)
      (is (search "Nothing is underway" (act k (obj "action" "status"))))
      (is (search "Underway: Showing operator my outfits"
                  (act k (obj "action" "start" "intention" "Showing operator my outfits" "kind" "show" "minutes" 10
                              "next" (list "the Christmas set" "the swimwear")))))
      (let ((line (first (pai-v3.api::activity-lines k))))
        (is (search "I am in the middle of: Showing operator my outfits (show, my own" line) "their present opens inside it")
        (is (search "No step recorded yet." line) "never ahead of the world: nothing claimed before it happened")
        (is (search "Planned next: the Christmas set; the swimwear." line) "next is said as a plan"))
      (is (search "Give its outcome" (act k (obj "action" "step" "step" "the Christmas set"))) "a step needs its outcome")
      (act k (obj "action" "step" "step" "the Christmas set" "outcome" "done" "detail" "showing: 7 of 7"))
      (is (search "Done so far: the Christmas set (done: showing: 7 of 7)." (first (pai-v3.api::activity-lines k))))
      (is (search "already in the middle of" (act k (obj "action" "start" "intention" "Something else"))) "one at a time")
      (is (search "Say why it was dropped" (act k (obj "action" "end" "state" "dropped"))) "a drop is never silent")
      (is (search "Ended (done)" (act k (obj "action" "end" "state" "done"))))
      (is (null (pai-v3.api::activity-lines k)) "and their present is their own again"))))

(deftest an-activity-past-its-bound-pauses-and-asks
  (with-clock
    (with-temp-kernel (k)
      (act k (obj "action" "start" "intention" "Get the application signed" "kind" "errand" "minutes" 30))
      (advance 1500)
      (pai-v3.api::activity-sweep k)
      (is (search "bound in 5 min" (first (pai-v3.api::activity-lines k))) "inside its bound, untouched")
      (advance 600)
      (pai-v3.api::activity-sweep k)
      (let ((lines (pai-v3.api::activity-lines k)))
        (is (= 1 (length lines)))
        (is (search "Paused: Get the application signed (it reached its bound: continue" (first lines)) "it asks, it does not lapse silently"))
      (is (search "Resumed" (act k (obj "action" "resume" "minutes" 20))))
      (is (search "bound in 20 min" (first (pai-v3.api::activity-lines k))) "resuming with minutes extends the bound"))))

(deftest at-most-two-wait-behind-the-one-underway
  (with-clock
    (with-temp-kernel (k)
      (dotimes (i 2)
        (act k (obj "action" "start" "intention" (format nil "Task ~d" i)))
        (act k (obj "action" "pause" "reason" "interrupted")))
      (act k (obj "action" "start" "intention" "Task 2"))
      (act k (obj "action" "pause" "reason" "interrupted"))
      (is (search "Two activities are already paused" (act k (obj "action" "start" "intention" "Task 3"))))
      (is (= 2 (count-if (lambda (l) (search "Paused:" l)) (pai-v3.api::activity-lines k))) "the present shows at most two"))))

(deftest what-they-are-in-the-middle-of-sits-just-before-now
  ;; operator, 2026-11-22: their plan belongs beside "Now", not inside "The operator's day".
  (with-clock
    (with-temp-kernel (k)
      (act k (obj "action" "start" "intention" "Tending the reading list" "next" (list "the Calvino chapter")))
      (dolist (profile '("operator-turn" "private-cognition"))
        (let* ((slots (mapcar #'first (gethash profile pai-v3.mind::*context-profiles*)))
               (at (position :underway slots)))
          (is at (format nil "~a has the section" profile))
          (is (eql (1+ at) (position :clock slots)) (format nil "in ~a, just before Now" profile))))
      (let ((lines (funcall (gethash :underway pai-v3.mind::*slot-sources*) k (list :audience "operator") 400)))
        (is (search "I am in the middle of: Tending the reading list" (first lines)))
        (is (search "Planned next: the Calvino chapter." (first lines))))
      (is (null (funcall (gethash :underway pai-v3.mind::*slot-sources*) k (list :audience "peer:beta") 400))
          "never in a crew-facing thought"))))

(deftest an-activity-in-a-lane-closes-back-into-it
  ;; Design item 9: a pursuit opened from a lane ends as a visit to it.
  (with-clock
    (with-temp-kernel (k)
      (let* ((lane (lambda (args) (funcall (pai-v3.mind::tool-run (gethash "lane" pai-v3.mind::*tools*)) k nil args)))
             (out (funcall lane (obj "action" "open" "title" "Automata" "thesis" "Machines that act" "why" "mine")))
             (id (subseq out (+ 7 (search "Opened " out)) (position #\: out))))
        (act k (obj "action" "start" "intention" "Read about the Jaquet-Droz writer" "kind" "pursuit" "link" id))
        (is (search "It belongs to my lane Automata" (first (pai-v3.api::activity-lines k))))
        (act k (obj "action" "step" "step" "the cam drum chapter" "outcome" "done"))
        (is (search "Visited Automata" (act k (obj "action" "end" "state" "done" "delta" 0.05d0))) "ending it records the visit")
        (is (= 1 (sql-value (kernel-db k) "SELECT visits FROM becoming_lanes WHERE id=?1 LIMIT 1" id)))
        (is (search "the cam drum chapter" (sql-value (kernel-db k) "SELECT note FROM lane_visits WHERE lane_id=?1 LIMIT 1" id))
            "with what was done")))))

(deftest the-operator-speaking-pauses-it-except-a-show
  (with-clock
    (with-temp-kernel (k)
      (act k (obj "action" "start" "intention" "Tidy the docket" "kind" "errand"))
      (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text "hey" :origin (obj "principal_type" "operator"))
      (is (search "Paused: Tidy the docket (the operator spoke" (first (pai-v3.api::activity-lines k))) "paused, never dropped")
      (act k (obj "action" "resume"))
      (act k (obj "action" "end" "state" "done"))
      (act k (obj "action" "start" "intention" "Showing my outfits" "kind" "show"))
      (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text "nice" :origin (obj "principal_type" "operator"))
      (is (search "I am in the middle of: Showing my outfits" (first (pai-v3.api::activity-lines k))) "a show is performed for them"))))

(deftest opening-lines-are-counted
  ;; Gamma's measure: does a thought inside an activity open from it?
  (with-clock
    (with-temp-kernel (k)
      (act k (obj "action" "start" "intention" "Showing my outfits" "kind" "show" "next" (list "the Christmas set")))
      (advance 5)
      (append! k "thought.ended" (obj "thought_id" 901 "outcome" "concluded" "summary" (format nil "Next is the Christmas set.~%more")))
      (append! k "thought.ended" (obj "thought_id" 902 "outcome" "concluded" "summary" "Where was I? Let me check the ledger."))
      (multiple-value-bind (n cited) (pai-v3.api::activity-openings k)
        (is (= 2 n)) (is (= 1 cited)))
      (is (search "2 thoughts ended inside it, 1 opening from it" (act k (obj "action" "status"))))
      (is (search "Thoughts that ended inside it: 2, 1 opening from it." (act k (obj "action" "end" "state" "done")))
          "the count is given at the end, when it is complete (Beta)"))))

(deftest a-thought-ending-in-a-pause-is-still-inside-it
  ;; Alpha, Gamma: thoughts that ended while it was paused were never counted.
  (with-clock
    (with-temp-kernel (k)
      (act k (obj "action" "start" "intention" "Old errand"))
      (act k (obj "action" "pause" "reason" "later"))
      (advance 5)
      (act k (obj "action" "start" "intention" "Reading the Writer chapter"))
      (advance 5)
      (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text "hey" :origin (obj "principal_type" "operator"))
      (append! k "thought.ended" (obj "thought_id" 911 "outcome" "replied" "summary" "Hi, I paused the Writer chapter to answer."))
      (is (search "Since it started: 1 thought ended inside it, 1 opening from it" (act k (obj "action" "status")))
          "counted, and shown, while paused")
      (is (= 1 (sql-value (kernel-db k) "SELECT count(*) FROM activity_openings a JOIN activities b ON b.id=a.activity_id WHERE b.intention='Reading the Writer chapter' LIMIT 1"))
          "credited to the newer one, not the older paused one"))))

(deftest a-pause-past-its-bound-is-asked-about-once
  ;; Gamma 63 min, Beta 124 min: a pause sat and nothing asked.
  (with-clock
    (with-temp-kernel (k)
      (act k (obj "action" "start" "intention" "Reading the Writer chapter" "minutes" 60))
      (advance 600)
      (act k (obj "action" "pause" "reason" "back after supper"))
      (advance 1500)
      (pai-v3.api::activity-pause-sweep k)
      (is (= 0 (length (latest-event-ids k "activity.asked" 5))) "inside the bound, nothing")
      (advance 400)
      (pai-v3.api::activity-pause-sweep k)
      (pai-v3.api::activity-pause-sweep k)
      (is (= 1 (length (latest-event-ids k "activity.asked" 5))) "past it, asked once")
      (is (search "back after supper" (sql-value (kernel-db k) "SELECT reason FROM thoughts ORDER BY id DESC LIMIT 1"))
          "their own reason quoted back")
      (act k (obj "action" "resume"))
      (is (search "bound in 50 min" (first (pai-v3.api::activity-lines k)))
          "the bound moved on by the time paused (Alpha)"))))

(deftest an-operator-pause-is-timed-from-when-they-went-quiet
  (with-clock
    (with-temp-kernel (k)
      (act k (obj "action" "start" "intention" "Tidy the docket" "kind" "errand"))
      (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text "hey" :origin (obj "principal_type" "operator"))
      (advance 1500)
      (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text "still here" :origin (obj "principal_type" "operator"))
      (advance 900)
      (pai-v3.api::activity-pause-sweep k)
      (is (= 0 (length (latest-event-ids k "activity.asked" 5))) "40 min paused, but they spoke 15 min ago")
      (advance 1000)
      (pai-v3.api::activity-pause-sweep k)
      (is (= 1 (length (latest-event-ids k "activity.asked" 5))) "asked once they have been quiet for the bound"))))

(deftest a-cue-brings-a-paused-activity-back
  ;; Sam: a matching thing turning up is the cue, not the clock.
  (with-clock
    (with-temp-kernel (k)
      (act k (obj "action" "start" "intention" "Reading about the Jaquet-Droz Writer" "next" (list "the cam drum")))
      (act k (obj "action" "pause" "reason" "later"))
      (advance 600)
      (let ((open (open-items-about k (list "Jaquet-Droz") "operator")))
        (is (find-if (lambda (l) (search "Waiting, paused 10 min ago: Reading about the Jaquet-Droz Writer" l)) open)))
      (is (find-if (lambda (l) (search "Jaquet-Droz" l)) (open-items-about k (list "cam drum") "operator")) "its plan names it too")
      (is (notany (lambda (l) (search "Jaquet-Droz" l)) (open-items-about k (list "Calvino") "operator")) "not for anything else")
      (is (notany (lambda (l) (search "Jaquet-Droz" l)) (open-items-about k (list "Jaquet-Droz") "peer:beta")) "never to the crew"))))

(defun cue-words-vector (text)
  (let ((v (make-list 64 :initial-element 0.0)))
    (loop with start = 0
          for end = (position-if-not #'alpha-char-p text :start start)
          for word = (string-downcase (subseq text start (or end (length text))))
          when (> (length word) 3) do (incf (nth (mod (sxhash word) 64) v) 1.0)
          while end do (setf start (1+ end)))
    v))

(deftest what-a-thought-is-about-can-bear-on-a-paused-activity
  ;; Step 2 of the operator's cue: by meaning, not only by a name.
  (with-clock
    (with-temp-kernel (k)
      (let ((pai-v3.mind::*embedder* (lambda (texts) (mapcar #'cue-words-vector texts)))
            (pai-v3.mind::*embedding-cache* '()))
        (clrhash pai-v3.api::*activity-vectors*)
        (act k (obj "action" "start" "intention" "Reading about writing automata" "next" (list "clockwork writing automata")))
        (act k (obj "action" "pause" "reason" "later"))
        (let ((lines (funcall (gethash :underway pai-v3.mind::*slot-sources*) k
                              (list :audience "operator" :task "Reading about clockwork writing automata") 400)))
          (is (search "bears on it" (first lines)) "a thought about it marks it"))
        (is (= 1 (length (latest-event-ids k "activity.cued" 5))) "recorded")
        (act k (obj "action" "resume")) (advance 5) (act k (obj "action" "pause" "reason" "again"))
        (let ((aid (first (sql-row (kernel-db k) "SELECT id FROM activities WHERE state='paused' LIMIT 1"))))
          (append! k "activity.asked" (obj "activity_id" aid "cause" "self" "thought_id" 777)))
        (funcall (gethash :underway pai-v3.mind::*slot-sources*) k
                 (list :audience "operator" :thought-id 777 :task "You paused Reading about writing automata 30 min ago") 400)
        (is (= 1 (length (latest-event-ids k "activity.cued" 5))) "the ask's own thought is not counted as a cue (Beta)")
        (funcall (gethash :underway pai-v3.mind::*slot-sources*) k
                 (list :audience "operator" :thought-id 778 :task "Reading about writing automata and clockwork") 400)
        (is (= 2 (length (latest-event-ids k "activity.cued" 5))) "another thought that names it still counts (Alpha)")
        (funcall (gethash :underway pai-v3.mind::*slot-sources*) k (list :audience "operator" :task "clockwork automata writing") 400)
        (is (= 2 (length (latest-event-ids k "activity.cued" 5))) "once per pause")
        (let ((lines (funcall (gethash :underway pai-v3.mind::*slot-sources*) k
                              (list :audience "operator" :task "Groceries tomorrow morning, milk and eggs") 400)))
          (is (not (search "bears on it" (first lines))) "an unrelated one does not"))))))

(deftest a-planned-activity-continues-on-its-own
  ;; Gamma, v3-cgz: a three-act show stopped after act one.
  (with-clock
    (with-temp-kernel (k)
      (act k (obj "action" "start" "intention" "A three-act show" "kind" "show" "next" (list "act two" "act three")))
      (act k (obj "action" "step" "step" "act one" "outcome" "done"))
      (advance 30)
      (pai-v3.api::activity-continue-sweep k)
      (is (null (latest-event-ids k "activity.continued" 5)) "not while it was just touched")
      (advance 40)
      (pai-v3.api::activity-continue-sweep k)
      (let ((ids (latest-event-ids k "activity.continued" 5)))
        (is (= 1 (length ids)) "asked once")
        (is (search "Planned next: act two; act three"
                    (sql-value (kernel-db k) "SELECT reason FROM thoughts ORDER BY id DESC LIMIT 1"))))
      (pai-v3.api::activity-continue-sweep k)
      (is (= 1 (length (latest-event-ids k "activity.continued" 5))) "not again while that thought is open"))))

(deftest an-activity-waiting-or-done-is-not-continued
  (with-clock
    (with-temp-kernel (k)
      (act k (obj "action" "start" "intention" "Get the spec reviewed" "next" (list "read Beta's answer")))
      (act k (obj "action" "step" "step" "asked Beta" "outcome" "unanswered"))
      (advance 120)
      (pai-v3.api::activity-continue-sweep k)
      (is (null (latest-event-ids k "activity.continued" 5)) "an unanswered step waits (Beta)")
      (act k (obj "action" "pause" "reason" "waiting on Beta"))
      (advance 120)
      (pai-v3.api::activity-continue-sweep k)
      (is (null (latest-event-ids k "activity.continued" 5)) "a pause is waiting")
      (act k (obj "action" "resume"))
      (act k (obj "action" "plan"))
      (advance 120)
      (pai-v3.api::activity-continue-sweep k)
      (is (null (latest-event-ids k "activity.continued" 5)) "nothing planned, nothing to continue"))))

(deftest past-the-cap-it-asks-to-decide-once-and-stops
  ;; Alpha: past twelve, the ask went on every minute and left no record.
  (with-clock
    (with-temp-kernel (k)
      (act k (obj "action" "start" "intention" "A long show" "next" (list "more")))
      (dotimes (i 16)
        (advance 70)
        (pai-v3.api::activity-continue-sweep k)
        (let ((tid (sql-value (kernel-db k) "SELECT max(id) FROM thoughts LIMIT 1")))
          (when tid (append! k "thought.ended" (obj "thought_id" tid "outcome" "concluded" "summary" "x")))))
      (is (= 13 (length (latest-event-ids k "activity.continued" 40))) "twelve continuations and one ask to decide, all recorded")
      (is (search "Decide now" (sql-value (kernel-db k) "SELECT reason FROM thoughts ORDER BY id DESC LIMIT 1")))
      (is (equal "cap" (obj-get (event-payload (event-by-id k (first (latest-event-ids k "activity.continued" 1)))) "cause"))
          "the decide-now ask is told from a continuation on the record"))))

(deftest a-replan-counts-as-touching-it
  ;; Beta: the thought that planned it is still at work on it.
  (with-clock
    (with-temp-kernel (k)
      (act k (obj "action" "start" "intention" "Forgeries"))
      (advance 2400)
      (act k (obj "action" "plan" "next" (list "Vinland Map axis question")))
      (advance 30)
      (pai-v3.api::activity-continue-sweep k)
      (is (null (latest-event-ids k "activity.continued" 5)) "not thirty seconds after the plan")
      (advance 40)
      (pai-v3.api::activity-continue-sweep k)
      (is (= 1 (length (latest-event-ids k "activity.continued" 5))) "a minute after it, yes"))))

(deftest paused-activity-shows-when-it-was-asked-and-cued
  ;; Bead v3-j2u.9: :underway paused lines report when the pause-ask and cue fired,
  ;; and live activity lines are exposed to the context cull judge.
  (with-clock
    (with-temp-kernel (k)
      (act k (obj "action" "start" "intention" "Check the medieval map" "minutes" 60))
      (act k (obj "action" "pause" "reason" "later"))
      (let ((aid (first (sql-row (kernel-db k) "SELECT id FROM activities WHERE state='paused' LIMIT 1"))))
        (advance 600)
        (append! k "activity.cued" (obj "activity_id" aid "distance" 0.42d0))
        (advance 1200)
        (append! k "activity.asked" (obj "activity_id" aid "cause" "self" "thought_id" 555))
        (advance 300)
        (let ((line (first (pai-v3.api::activity-lines k))))
          (is (search "asked 5 min ago" line) "paused line states when the backstop asked")
          (is (search "cued 25 min ago" line) "paused line states when a cue fired"))
        (is (find-if (lambda (l) (search "Check the medieval map" l))
                     (pai-v3.api::%activity-cull-context k (list :audience "operator")))
            "cull hook exposes paused activity for operator audience")
        (is (null (pai-v3.api::%activity-cull-context k (list :audience "peer:beta")))
            "cull hook withholds operator activities from peer audiences")))))

(run-suite "api-activity")
