(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)
(use-package '#:pai-v3.api)

;;; Now-window (v3-j2u.4; docs/design/continuity-and-becoming.md §1.1):
;;; decaying, receipted working memory behind now_window.enabled.

(defparameter *op* (obj "principal_type" "operator"))

(deftest canonical-decay-and-bounded-pruning
  (with-clock
    (with-temp-kernel (k)
      (let ((id1 (note-now-signal k :kind "watch" :source-kind "watch"
                                  :summary "First notice from the watch"
                                  :salience 0.80d0 :half-life-s 3600)))
        (is id1 "authoritative write path returned an id")
        (let* ((s0 (first (now-visible-signals k "operator" :pass-at (now))))
               (s1 (first (now-visible-signals k "operator" :pass-at (+ (now) 3600)))))
          (is (< (abs (- (getf s0 :salience) 0.80d0)) 0.001d0) "at t=0, full salience")
          (is (< (abs (- (getf s1 :salience) 0.40d0)) 0.001d0) "after one half-life, exactly halved")
          (is (equal "watch" (getf s0 :source-kind)) "receipt carries source_kind")
          (is (stringp (getf s0 :received-at)) "receipt carries received_at"))
        ;; Advance 6 half-lives (0.80 / 64 = 0.0125 < 0.05 prune floor) and insert a fresh signal
        (advance (* 6 3600))
        (note-now-signal k :kind "affect" :source-kind "feel" :summary "Fresh feeling" :salience 0.70d0 :half-life-s 7200)
        (is (null (sql-row (kernel-db k) "SELECT id FROM now_window WHERE id=?1 LIMIT 1" id1))
            "decayed signal (< 0.05) was pruned deterministically on insert")
        ;; Verify hard 128-row cap
        (dotimes (i 135)
          (note-now-signal k :kind "attended" :source-kind "tool"
                           :summary (format nil "Burst item ~d" i)
                           :salience (if (< i 5) 0.20d0 0.85d0) :half-life-s 7200))
        (is (<= (sql-value (kernel-db k) "SELECT count(*) FROM now_window WHERE state='active' LIMIT 1") 128)
            "now_window never exceeds 128 active rows")))))

(deftest unified-audience-filter-and-neutrality-firewall
  (with-clock
    (with-temp-kernel (k)
      (note-now-signal k :kind "affect" :source-kind "appraisal"
                       :summary "Private operator health worry"
                       :audience "operator" :sensitivity "operator-only" :salience 0.95d0)
      (note-now-signal k :kind "arrival" :source-kind "watch"
                       :summary "Public weather note"
                       :audience "public" :sensitivity "public" :salience 0.60d0)
      (let ((op (now-visible-signals k "operator"))
            (ext (now-visible-signals k "external"))
            (peer (now-visible-signals k "peer:beta")))
        (is (= 2 (length op)) "operator sees both operator_only and public signals")
        (is (= 1 (length ext)) "external sees only public signal")
        (is (equal "Public weather note" (getf (first ext) :summary)))
        (is (= 1 (length peer)) "peer sees only public signal")
        (is (notany (lambda (s) (search "health" (getf s :summary))) peer)
            "operator_only never leaks to peer")
        ;; Neutrality firewall (v3-j2u.7): now.signal NEVER queues a thought
        (is (= 0 (sql-value (kernel-db k) "SELECT count(*) FROM thoughts WHERE status IN ('queued','running') LIMIT 1"))
            "Now-window never interrupts or starts thoughts")))))

(deftest single-switch-governs-stream-slot-and-lane-feeder
  (with-clock
    (with-temp-kernel (k)
      (let* ((lane-fn (pai-v3.mind::tool-run (gethash "lane" pai-v3.mind::*tools*)))
             (out1 (funcall lane-fn k nil (obj "action" "open" "title" "Forgeries" "thesis" "How fakes work" "why" "mine" "trigger_kind" "self")))
             (id1 (subseq out1 (+ 7 (search "Opened " out1)) (position #\: out1)))
             (out2 (funcall lane-fn k nil (obj "action" "open" "title" "Clockwork" "thesis" "Early automata" "why" "mine" "trigger_kind" "self")))
             (id2 (subseq out2 (+ 7 (search "Opened " out2)) (position #\: out2))))
        ;; Visit both once so both have equal visits (1) and equal taste (0.60)
        (funcall lane-fn k nil (obj "action" "visit" "lane_id" id1 "note" "first read" "delta" 0.10d0))
        (funcall lane-fn k nil (obj "action" "visit" "lane_id" id2 "note" "first read" "delta" 0.10d0))
        (note-now-signal k :kind "attended" :source-kind "activity" :entity-key id2
                         :summary "Paused work on Jaquet-Droz clockwork cams"
                         :salience 0.90d0 :half-life-s 7200)
        ;; Switch OFF (default): :stream does not show now_window and feeder stays 0
        (is (null (funcall (gethash :stream pai-v3.mind::*slot-sources*) k (list :audience "operator") 600))
            "with now_window.enabled=false, :stream keeps legacy watch-only path")
        (let ((r-off (pai-v3.mind::ranked-lanes k 2)))
          (is (< (abs (- (sixth (first r-off)) (sixth (second r-off)))) 0.0001d0)
              "with now_window.enabled=false, feeder stays 0 so equal lanes tie"))
        ;; Flip single switch ON
        (change-setting k "now_window.enabled" t :origin *op*)
        (let ((lines (funcall (gethash :stream pai-v3.mind::*slot-sources*) k (list :audience "operator") 600)))
          (is (= 1 (length lines)) "with now_window.enabled=true, :stream renders now_window")
          (is (search "attended/activity" (first (first lines))) "stream line carries attribution")
          (is (search "Jaquet-Droz" (first (first lines)))))
        (let ((r-on (pai-v3.mind::ranked-lanes k 2))
              (inv (pai-v3.mind::lanes-invitation k)))
          (is (equal id2 (first (first r-on))) "matching now-window signal lifts lane id2 via 0.10 * F_now")
          (is (> (sixth (first r-on)) (sixth (second r-on))))
          (is (search "lifted by now-window (attended/activity" inv)
              "lanes-invitation includes arrival-time + source receipt"))
        ;; Anti-rut check: a brand-new unvisited lane STILL outranks a visited lane with max feeder
        (let* ((out3 (funcall lane-fn k nil (obj "action" "open" "title" "Brand new edge" "thesis" "Fresh" "why" "mine" "trigger_kind" "self")))
               (id3 (subseq out3 (+ 7 (search "Opened " out3)) (position #\: out3))))
          (is (equal id3 (first (first (pai-v3.mind::ranked-lanes k 3))))
              "unvisited lane still outranks a feeder-boosted visited lane"))))))

(deftest authoritative-emitters-feed-now-window
  (with-clock
    (with-temp-kernel (k)
      ;; 1. feel tool -> affect/feel
      (let* ((th (request-thought k "introspection" "checking in" :audience "operator"))
             (feel-fn (pai-v3.mind::tool-run (gethash "feel" pai-v3.mind::*tools*))))
        (funcall feel-fn k th (obj "changes" (obj "valence" 0.15d0) "cause" "good talk"))
        ;; 2. activity pause with lane link -> attended/activity with entity_key=lane
        (let* ((act-fn (pai-v3.mind::tool-run (gethash "activity" pai-v3.mind::*tools*))))
          (funcall act-fn k th (obj "action" "start" "intention" "Map reading" "link" "lane-abc"))
          (funcall act-fn k th (obj "action" "pause" "reason" "break")))
        ;; 3. thought.failed -> failure/tool
        (pai-v3.mind::conclude k (thought-row k th) "thought.failed"
                               (obj "class" "timeout" "reason" "model timed out") "failed")
        (let ((sigs (now-visible-signals k "operator" :limit 10)))
          (is (find-if (lambda (s) (and (equal "affect" (getf s :kind)) (equal "feel" (getf s :source-kind)))) sigs)
              "feel emitted an attributed affect/feel signal")
          (is (find-if (lambda (s) (and (equal "attended" (getf s :kind)) (equal "lane-abc" (getf s :entity-key)))) sigs)
              "activity pause emitted attended/activity linked to its lane")
          (is (find-if (lambda (s) (and (equal "failure" (getf s :kind)) (search "timed out" (getf s :summary)))) sigs)
              "thought.failed emitted a failure/tool signal"))))))

(run-suite "mind-now-window")
