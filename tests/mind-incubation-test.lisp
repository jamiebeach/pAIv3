(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)

;;; Overnight incubation & Between-Receipt (v3-okh.8;
;;; docs/design/continuity-and-becoming.md §2, Rev 2).

(defun inc-tool (k args &optional tid)
  (funcall (pai-v3.mind::tool-run (gethash "incubation" pai-v3.mind::*tools*)) k tid args))

(deftest fragment-pile-enforces-ttl-and-64-row-cap
  (with-clock
    (with-temp-kernel (k)
      (let ((old-id (note-incubation-fragment k :text "Old unresolved fragment on forgery" :source-kind "concern" :concern-id "c-1")))
        (is old-id)
        (advance (* 15 86400))
        (note-incubation-fragment k :text "Fresh fragment after 15 days" :source-kind "concern" :concern-id "c-2")
        (is (null (sql-row (kernel-db k) "SELECT id FROM incubation_fragments WHERE id=?1 LIMIT 1" old-id))
            "fragment older than 14-day TTL is pruned deterministically on insert")
        (dotimes (i 70)
          (note-incubation-fragment k :text (format nil "Fragment ~d about automata" i) :source-kind "lane" :lane-id "lane-1"))
        (is (<= (sql-value (kernel-db k) "SELECT count(*) FROM incubation_fragments WHERE state='active' LIMIT 1") 64)
            "active fragment pile never exceeds 64 rows")))))

(deftest nightly-incubation-bridges-distinct-threads-with-between-receipt
  (with-clock
    (with-temp-kernel (k)
      (let* ((lane-fn (pai-v3.mind::tool-run (gethash "lane" pai-v3.mind::*tools*)))
             (out1 (funcall lane-fn k nil (obj "action" "open" "title" "Forgeries" "thesis" "Medieval fakes" "why" "mine" "trigger_kind" "self")))
             (lane1 (subseq out1 (+ 7 (search "Opened " out1)) (position #\: out1)))
             (out2 (funcall lane-fn k nil (obj "action" "open" "title" "Clockwork" "thesis" "Automata cams" "why" "mine" "trigger_kind" "self")))
             (lane2 (subseq out2 (+ 7 (search "Opened " out2)) (position #\: out2))))
        ;; Visit both lanes once so they start tied
        (funcall lane-fn k nil (obj "action" "visit" "lane_id" lane1 "note" "Institutional provenance archives in forgery verdicts" "delta" 0.05d0))
        (funcall lane-fn k nil (obj "action" "visit" "lane_id" lane2 "note" "Clockwork writing cams" "delta" 0.05d0))
        ;; Add a cross-thread concern fragment that shares vocabulary with lane1's provenance note
        (note-incubation-fragment k :text "Provenance archives fail when institutional verification relies on a single chain"
                                  :source-kind "concern" :concern-id "c-prov-1" :thought-id 9001)
        (let* ((*incubation-synthesizer*
                 (lambda (kernel pair)
                   (declare (ignore kernel pair))
                   (values "Both the forgery lane and concern c-prov-1 hinge on single-chain provenance archives." 0.80d0)))
               (res (run-incubation-pass k "2026-11-23")))
          (is (= 1 (obj-get res "promoted")) "promoted one cross-thread bridge (<= 2 per night)")
          (let* ((open (open-incubation-promotions k))
                 (p (first open)))
            (is (= 1 (length open)))
            (is (equal "2026-11-23" (getf p :day)) "receipt records day")
            (is (= 2 (length (getf p :origin-fragment-ids))) "receipt names both origin fragments")
            (is (member "c-prov-1" (getf p :origin-concern-ids) :test #'equal) "receipt names origin concern")
            (is (equal lane1 (getf p :origin-lane-id)) "receipt names origin lane")
            ;; Running again the same night does not duplicate the same fragment pair
            (is (= 0 (obj-get (run-incubation-pass k "2026-11-23") "promoted")) "idempotent per fragment pair")
            ;; Causal arrival-changed = behavior-changed: lane1 now outranks lane2 by 0.15 * 0.80 = 0.12
            (let ((ranked (pai-v3.mind::ranked-lanes k 2))
                  (inv (pai-v3.mind::lanes-invitation k)))
              (is (equal lane1 (first (first ranked))) "incubation promotion lifts lane1 above previously tied lane2")
              (is (> (- (sixth (first ranked)) (sixth (second ranked))) 0.11d0))
              (is (search "overnight incubation" inv) "lanes-invitation surfaces the verifiable Between-Receipt")
              (is (search "single-chain provenance archives" inv)))
            ;; Recognizable fallibility (Alpha #29): rejected promotion stays visibly recorded as theirs
            (is (search "Settled" (inc-tool k (obj "action" "settle" "promotion_id" (getf p :id)
                                                   "outcome" "rejected" "note" "surface word overlap only"))))
            (is (null (open-incubation-promotions k)) "settled promotion leaves open list")
            (let ((listed (inc-tool k (obj "action" "list"))))
              (is (search "[rejected]" listed) "rejected hypothesis stays visibly recorded")
              (is (search "surface word overlap only" listed)))))))))

(deftest unattached-incubation-edge-surfaces-in-free-time
  (with-clock
    (with-temp-kernel (k)
      (note-incubation-fragment k :text "Epistemic calibration across repeated self-checks" :source-kind "concern" :concern-id "c-a")
      (note-incubation-fragment k :text "Repeated self-checks drift without external calibration" :source-kind "concern" :concern-id "c-b")
      (let ((*incubation-synthesizer*
              (lambda (kernel pair)
                (declare (ignore kernel pair))
                (values "External anchors may be needed to keep repeated self-checks calibrated." 0.75d0))))
        (run-incubation-pass k "2026-11-23")
        (let ((inv (pai-v3.mind::lanes-invitation k)))
          (is (stringp inv) "unattached incubation edge surfaces even before any lane exists")
          (is (search "Overnight incubation edges" inv))
          (is (search "External anchors" inv))
          (is (search "c-a" inv)))))))

(run-suite "mind-incubation")
