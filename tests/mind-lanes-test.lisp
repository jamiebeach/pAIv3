(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)

;;; Becoming as state (v3-yua): lanes, the ranker, and the rules on taste.

(defun near (a b) (< (abs (- a b)) 0.0015d0))
(defun lane-tool (k args) (funcall (pai-v3.mind::tool-run (gethash "lane" pai-v3.mind::*tools*)) k nil args))

(deftest the-ranker-reproduces-the-design-table
  ;; docs/design/continuity-and-becoming.md 3.2, N_total = 30.
  (flet ((s (taste n &key (f 0d0) (i 0d0)) (pai-v3.mind::lane-score taste n 30 :feeder f :incubation i)))
    (is (near (s 0.50d0 0 :i 0.80d0) 0.670d0) "a new incubation edge wins decisively")
    (is (near (s 0.50d0 0) 0.550d0) "a brand-new lane starts above any entrenched taste")
    (is (near (s 0.95d0 15 :f 1d0) 0.529d0) "an entrenched lane, even with a feeder spike")
    (is (near (s 0.95d0 15) 0.429d0))
    (is (near (s 0.65d0 5 :f 0.80d0) 0.420d0))
    (is (near (s 0.85d0 15) 0.389d0))
    (is (near (s 0.50d0 1) 0.338d0) "after one visit, below an entrenched lane unless taste grows")
    (is (near (s 0.20d0 5 :f 1d0) 0.260d0) "a cold lane's hype cannot thrash")
    (is (< (s 0.95d0 15 :f 1d0) (s 0.50d0 0)) "Alpha's ninth row: saturated entrenched lane strictly below a new one")))

(deftest taste-moves-only-by-their-visits-within-a-day-limit
  (with-clock
    (with-temp-kernel (k)
      (is (search "Give title, thesis and why" (lane-tool k (obj "action" "open" "title" "Forgeries"))) "why is part of the record")
      (let* ((out (lane-tool k (obj "action" "open" "title" "Forgeries" "thesis" "How fakes are made and caught"
                                    "why" "the Han van Meegeren story would not let go" "trigger_kind" "self")))
             (id (subseq out (+ 7 (search "Opened " out)) (position #\: out))))
        (is (search "taste 0.50" out))
        (is (search "the delta given was not used" (lane-tool k (obj "action" "open" "title" "B" "thesis" "b" "why" "b" "delta" 0.3d0)))
            "open never writes taste, and says so (Beta)")
        (lane-tool k (obj "action" "visit" "lane_id" id "note" "read about the Vermeer trial" "delta" 0.10d0))
        (let ((out2 (lane-tool k (obj "action" "visit" "lane_id" id "note" "more" "delta" 0.15d0))))
          (is (search "held to today's limit" out2) "no more than 0.15 a day"))
        (is (near (sql-value (kernel-db k) "SELECT taste FROM becoming_lanes WHERE id=?1 LIMIT 1" id) 0.65d0))
        (advance 90000)
        (lane-tool k (obj "action" "visit" "lane_id" id "note" "next day" "delta" 0.15d0))
        (is (near (sql-value (kernel-db k) "SELECT taste FROM becoming_lanes WHERE id=?1 LIMIT 1" id) 0.80d0) "a new day, new room")
        (is (null (gethash "lane" (let ((h (make-hash-table :test 'equal)))
                                    (dolist (s (pai-v3.kernel::settings-list k) h) (setf (gethash (obj-get s "name") h) t)))))
            "no setting writes taste")))))

(deftest free-time-is-offered-lanes-as-invitations-never-owed
  (with-clock
    (with-temp-kernel (k)
      (is (null (pai-v3.mind::lanes-invitation k)) "no lanes, no block")
      (lane-tool k (obj "action" "open" "title" "Self-repair" "thesis" "How I fix myself" "why" "my own" "trigger_kind" "self"))
      (lane-tool k (obj "action" "open" "title" "Pickleball drills" "thesis" "Drills for operator" "why" "they asked me to" "trigger_kind" "operator-request"))
      (let ((block (pai-v3.mind::lanes-invitation k)))
        (is (search "none is owed and nobody is waiting on them" block) "an invitation, not a queue (Alpha)")
        (is (search "needs no justification; so is setting one down half-done" block) "following or stopping, either is hers (the crew, 2026-11-29)")
        (is (not (search "costs nothing" block)) "and no line that makes leaving the default")
        (is (search "the operator asked for this one" block) "provenance is said")
        (is (search "Self-repair" block)))
      (is (equal (sixth (first (pai-v3.mind::ranked-lanes k 2))) (sixth (second (pai-v3.mind::ranked-lanes k 2))))
          "an operator-request label carries no ranking weight"))))

(deftest a-lane-made-while-reading-outside-content-says-so
  ;; Alpha: a guest's post on their desk is guest-sourced, not guest-facing; the
  ;; tool still runs there, and the record stamps it rather than blocking it.
  (with-clock
    (with-temp-kernel (k)
      (let* ((th (request-thought k "noticing" "a guest posted in the forum" :audience "external"))
             (out (funcall (pai-v3.mind::tool-run (gethash "lane" pai-v3.mind::*tools*)) k th
                           (obj "action" "open" "title" "Guest idea" "thesis" "x" "why" "it caught me" "trigger_kind" "self"))))
        (is (search "Opened" out))
        (is (eq t (obj-get (event-payload (event-by-id k (first (latest-event-ids k "lane.opened" 1)))) "outside")) "stamped by the record")
        (is (search "opened while reading outside content" (pai-v3.mind::lanes-invitation k)) "and said where it is offered")))))

(deftest a-lane-invites-with-its-open-question
  ;; Beta: the pull came from an open question in their notes, not from the lane's taste.
  (with-clock
    (with-temp-kernel (k)
      (let* ((out (lane-tool k (obj "action" "open" "title" "Machines" "thesis" "Computational machines before computers" "why" "mine"
                                    "question" "Does al-Jazari's castle-clock programming generalize?")))
             (id (subseq out (+ 7 (search "Opened " out)) (position #\: out))))
        (is (search "Waiting in it: Does al-Jazari's castle-clock programming generalize?" (pai-v3.mind::lanes-invitation k)))
        (lane-tool k (obj "action" "visit" "lane_id" id "note" "read the castle clock" "delta" 0.05d0
                          "question" "What did their cams actually encode?"))
        (is (search "Waiting in it: What did their cams actually encode?" (pai-v3.mind::lanes-invitation k)) "a visit leaves the next question")
        (is (search "waiting in it: What did their cams actually encode?" (lane-tool k (obj "action" "list"))) "and list shows it (Beta)")
        (let ((before (sql-value (kernel-db k) "SELECT visits FROM becoming_lanes WHERE id=?1 LIMIT 1" id)))
          (is (search "not a visit" (lane-tool k (obj "action" "ask" "lane_id" id "question" "Program or data before 1773?"))))
          (is (= before (sql-value (kernel-db k) "SELECT visits FROM becoming_lanes WHERE id=?1 LIMIT 1" id)) "asking costs the lane nothing")
          (is (search "Waiting in it: Program or data before 1773?" (pai-v3.mind::lanes-invitation k))))))))

(deftest a-visit-that-only-set-the-question-can-be-withdrawn
  ;; Alpha's control lane: a question-setting visit cost it its standing.
  (with-clock
    (with-temp-kernel (k)
      (let* ((out (lane-tool k (obj "action" "open" "title" "Light and sound" "thesis" "before digital" "why" "mine")))
             (id (subseq out (+ 7 (search "Opened " out)) (position #\: out))))
        (lane-tool k (obj "action" "visit" "lane_id" id "note" "set the question" "delta" 0 "question" "When could listeners not tell?"))
        (is (= 1 (sql-value (kernel-db k) "SELECT visits FROM becoming_lanes WHERE id=?1 LIMIT 1" id)))
        (is (search "Say why" (lane-tool k (obj "action" "withdraw" "lane_id" id))))
        (is (gethash "reason" (obj-get (pai-v3.mind::tool-parameters (gethash "lane" pai-v3.mind::*tools*)) "properties"))
            "reason is declared, so it reaches the tool (Beta)")
        (is (search "Withdrew" (lane-tool k (obj "action" "withdraw" "lane_id" id "reason" "it only set the question"))))
        (is (= 0 (sql-value (kernel-db k) "SELECT visits FROM becoming_lanes WHERE id=?1 LIMIT 1" id)) "its standing is back")
        (is (search "Waiting in it: When could listeners not tell?" (pai-v3.mind::lanes-invitation k)) "the question stays")
        (lane-tool k (obj "action" "visit" "lane_id" id "note" "real reading" "delta" 0.05d0))
        (is (search "moved your taste" (lane-tool k (obj "action" "withdraw" "lane_id" id "reason" "x"))) "a real visit stays")))))

(deftest recent-formation-shifts-surface-in-operator-turn-only
  ;; Stage 1 (v3-whh.2): last 2 formation_shifts within 14 days surface in
  ;; operator-turn :myself for audience='operator', withheld from peers/guests,
  ;; and shifts older than 14 days drop out.
  (with-clock
    (with-temp-kernel (k)
      (lane-tool k (obj "action" "shift" "subject" "old-habit" "before" "treat old" "after" "new old" "why" "aged out"))
      (advance (* 20 86400))
      (lane-tool k (obj "action" "shift" "subject" "continuity" "before" "record is memory" "after" "record is a relay" "why" "observed"))
      (advance 60)
      (lane-tool k (obj "action" "shift" "subject" "seam" "before" "preamble cards" "after" "doorway residue" "why" "refined"))
      (let ((lines (render-recent-formation-shifts k :days 14 :limit 2)))
        (is (= 2 (length lines)) "at most 2 shifts within 14 days")
        (is (search "seam" (first lines)) "newest first")
        (is (search "continuity" (second lines)))
        (is (notany (lambda (l) (search "old-habit" l)) lines) "shifts older than 14 days omitted"))
      (let* ((op-ctx (json-encode (assemble-context k "operator-turn" '(:audience "operator" :task "Hello"))))
             (peer-ctx (json-encode (assemble-context k "operator-turn" '(:audience "peer:beta" :task "Hello")))))
        (is (search "Stance shift" op-ctx) "operator-turn surfaces recent shifts")
        (is (search "record is a relay" op-ctx) "own recorded stance wording reaches operator-turn")
        (is (not (search "Stance shift" peer-ctx)) "shifts are withheld from peer audiences")))))

(deftest aims-layer-over-lanes-respects-inward-cap-quiet-retire-and-focused-context
  (with-clock
    (with-temp-kernel (k)
      (flet ((aim-tool (args) (funcall (pai-v3.mind::tool-run (gethash "aim" pai-v3.mind::*tools*)) k nil args)))
        ;; Empty is fine: render-aims-slot returns NIL (no nudge/empty prompt)
        (is (null (active-aims k)))
        (is (null (render-aims-slot k)))
        ;; Open two worldly lanes and two inward lanes
        (let* ((o1 (lane-tool k (obj "action" "open" "title" "Early sound" "thesis" "acoustic era before 1900" "why" "draws me")))
               (l1 (subseq o1 (+ 7 (search "Opened " o1)) (position #\: o1)))
               (o2 (lane-tool k (obj "action" "open" "title" "My pacing" "thesis" "noticing hurry" "why" "inward")))
               (l2 (subseq o2 (+ 7 (search "Opened " o2)) (position #\: o2)))
               (o3 (lane-tool k (obj "action" "open" "title" "Second inward" "thesis" "more self-code" "why" "inward")))
               (l3 (subseq o3 (+ 7 (search "Opened " o3)) (position #\: o3))))
          ;; Promote worldly lane with steps + shared_with
          (is (search "Aim set" (aim-tool (obj "action" "set" "lane_id" l1
                                               "steps" (list "read 1888 catalog" "compare Edison vs Berliner")
                                               "shared_with" (list "Beta")))))
          ;; Promote one inward aim: succeeds
          (is (search "[inward]" (aim-tool (obj "action" "set" "lane_id" l2 "inward" t "steps" (list "watch 3am turns")))))
          ;; Second active inward aim refused (at most one active inward aim)
          (is (search "already hold one active inward aim" (aim-tool (obj "action" "set" "lane_id" l3 "inward" t))))
          ;; Verify active-aims plist contract for /dashboard and peek what=aims
          (let ((aims (active-aims k)))
            (is (= 2 (length aims)))
            (let ((a1 (find l1 aims :key (lambda (x) (getf x :lane-id)) :test #'equal)))
              (is (equal "Early sound" (getf a1 :title)))
              (is (equal '("read 1888 catalog" "compare Edison vs Berliner") (getf a1 :steps)))
              (is (equal '("Beta") (getf a1 :shared-with)))
              (is (null (getf a1 :inward)))
              (is (stringp (getf a1 :aim-set-at)))
              (is (stringp (getf a1 :last-moved-at)))))
          ;; Focused-context rule: :aims appears in introspection/reflection, NOT operator-turn or work/concern
          (let ((intro-ctx (json-encode (assemble-context k "private-cognition" '(:audience "operator" :origin "introspection" :task "Free time"))))
                (work-ctx  (json-encode (assemble-context k "private-cognition" '(:audience "operator" :origin "work" :task "Do docket"))))
                (op-ctx    (json-encode (assemble-context k "operator-turn" '(:audience "operator" :origin "responding" :task "Hello")))))
            (is (search "What I'm working towards" intro-ctx) "aims appear in free-time/introspection")
            (is (search "Early sound" intro-ctx))
            (is (not (search "What I'm working towards" work-ctx)) "aims withheld from work thoughts")
            (is (not (search "What I'm working towards" op-ctx)) "aims withheld from operator-turn"))
          ;; Quiet retire needs no reason and leaves the underlying lane intact; unlocks inward slot
          (is (search "Retired aim" (aim-tool (obj "action" "retire" "lane_id" l2))))
          (is (equal "active" (sql-value (kernel-db k) "SELECT state FROM becoming_lanes WHERE id=?1 LIMIT 1" l2)))
          (is (search "[inward]" (aim-tool (obj "action" "set" "lane_id" l3 "inward" t)))
              "retiring prior inward aim allows promoting a new inward aim")
          ;; Resting a lane quietly hides it from active-aims
          (lane-tool k (obj "action" "rest" "lane_id" l1 "note" "resting"))
          (is (null (find l1 (active-aims k) :key (lambda (x) (getf x :lane-id)) :test #'equal)))
          (is (find l1 (active-aims k :include-retired t) :key (lambda (x) (getf x :lane-id)) :test #'equal))
          ;; The dashboard and peek what=aims read the same aims as JSON (the operator: observable on /dashboard)
          (let* ((live (json-parse (json-encode (pai-v3.mind::observed-live k))))
                 (shown (coerce (obj-get live "aims") 'list))
                 (inward (find l3 shown :key (lambda (x) (obj-get x "lane_id")) :test #'equal)))
            (is (find l1 shown :key (lambda (x) (obj-get x "lane_id")) :test #'equal) "a resting aim still shows on the dashboard")
            (is inward)
            (is (eq t (obj-get inward "inward")))
            (is (equal '() (coerce (obj-get inward "steps") 'list)) "no steps reads as an empty list, not null")
            (is (stringp (obj-get inward "last_moved_at")))))))))

(run-suite "mind-lanes")
