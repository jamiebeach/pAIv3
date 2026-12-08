(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)

;;; One-loop declarative attention substrate tests (stage 2b).
;;; Uses ONLY synthetic policies and candidates — zero domain knowledge
;;; (no room, chat, docket, concern, or mail imports), per Kimi's
;;; declarative-policy rule (docs/design/one-loop.md).

(defun %synth-policy-map (&rest policies)
  (let ((ht (make-hash-table :test #'equal)))
    (dolist (p policies)
      (setf (gethash (focus-policy-name p) ht) p))
    ht))

(deftest attention-choose-enforces-deadline-and-not-before
  (let* ((t0 3980000000)
         (pol (make-focus-policy :name "synth-fast" :priority 50))
         (pmap (%synth-policy-map pol))
         (c-expired (make-focus-candidate :id "c-exp" :policy-ref "synth-fast"
                                          :submitted-at (- t0 20) :deadline (- t0 1)))
         (c-future (make-focus-candidate :id "c-fut" :policy-ref "synth-fast"
                                         :submitted-at t0 :not-before (+ t0 10))))
    ;; At t0: expired is rejected, future is deferred -> no winner.
    (multiple-value-bind (chosen deferred)
        (attention-choose (list c-expired c-future) t0 :policies pmap)
      (is (null chosen) "neither expired nor not-before candidate starts at t0")
      (let ((d-exp (find "c-exp" deferred :key (lambda (d) (getf d :id)) :test #'equal))
            (d-fut (find "c-fut" deferred :key (lambda (d) (getf d :id)) :test #'equal)))
        (is (equal (getf d-exp :reason) "expired") "expired candidate reason recorded")
        (is (equal (getf d-fut :reason) "not-before") "future candidate reason recorded")))
    ;; At t0 + 10: future candidate becomes eligible and wins; expired stays rejected.
    (multiple-value-bind (chosen deferred)
        (attention-choose (list c-expired c-future) (+ t0 10) :policies pmap)
      (is (and chosen (equal (focus-candidate-id chosen) "c-fut"))
             "candidate becomes eligible once now >= not-before")
      (is (= 1 (length deferred)) "only expired candidate remains deferred"))))

(deftest attention-choose-enforces-concurrency-group-without-blocking-other-groups
  (let* ((t0 3980000000)
         (p-alpha (make-focus-policy :name "synth-alpha" :priority 90
                                     :concurrency-group "alpha:serial" :max-concurrent 1))
         (p-beta (make-focus-policy :name "synth-beta" :priority 40
                                    :concurrency-group "beta:serial" :max-concurrent 1))
         (pmap (%synth-policy-map p-alpha p-beta))
         (c-alpha (make-focus-candidate :id "a1" :policy-ref "synth-alpha" :submitted-at t0))
         (c-beta (make-focus-candidate :id "b1" :policy-ref "synth-beta" :submitted-at t0))
         (busy (make-hash-table :test #'equal)))
    ;; Alpha is busy: beta still runs; alpha is deferred with group reason.
    (setf (gethash "alpha:serial" busy) 1)
    (multiple-value-bind (chosen deferred)
        (attention-choose (list c-alpha c-beta) (+ t0 5) :policies pmap :in-flight-groups busy)
      (is (and chosen (equal (focus-candidate-id chosen) "b1"))
             "unrelated concurrency group runs while alpha:serial is busy")
      (let ((da (find "a1" deferred :key (lambda (d) (getf d :id)) :test #'equal)))
        (is (equal (getf da :reason) "concurrency-busy:alpha:serial")
               "busy concurrency group recorded in deferred list")
        (is (= 5 (getf da :waited-s)) "wait duration computed from submitted-at")))
    ;; Once alpha clears, alpha outranks beta and wins.
    (setf (gethash "alpha:serial" busy) 0)
    (multiple-value-bind (chosen deferred)
        (attention-choose (list c-alpha c-beta) (+ t0 6) :policies pmap :in-flight-groups busy)
      (is (and chosen (equal (focus-candidate-id chosen) "a1"))
             "alpha wins once its concurrency group clears")
      (let ((db (find "b1" deferred :key (lambda (d) (getf d :id)) :test #'equal)))
        (is (equal (getf db :reason) "outranked") "lower-priority eligible candidate marked outranked")))))

(deftest attention-choose-orders-deterministically-and-prevents-starvation
  (let* ((t0 3980000000)
         (p-hi (make-focus-policy :name "synth-hi" :priority 80))
         (p-lo (make-focus-policy :name "synth-lo" :priority 50))
         (pmap (%synth-policy-map p-hi p-lo))
         ;; Same policy & priority & salience: older submitted-at wins (FIFO anti-starvation).
         (c-new (make-focus-candidate :id "c-new" :policy-ref "synth-lo"
                                      :priority 10 :salience 0.5d0 :submitted-at (+ t0 5)))
         (c-old (make-focus-candidate :id "c-old" :policy-ref "synth-lo"
                                      :priority 10 :salience 0.5d0 :submitted-at t0))
         ;; Higher salience breaks tie at same priority.
         (c-sal (make-focus-candidate :id "c-sal" :policy-ref "synth-lo"
                                      :priority 10 :salience 0.9d0 :submitted-at (+ t0 8)))
         ;; Higher policy priority beats all.
         (c-top (make-focus-candidate :id "c-top" :policy-ref "synth-hi"
                                      :priority 0 :salience 0.1d0 :submitted-at (+ t0 9))))
    (multiple-value-bind (chosen _)
        (attention-choose (list c-new c-old) (+ t0 10) :policies pmap)
      (declare (ignore _))
      (is (equal (focus-candidate-id chosen) "c-old") "oldest candidate wins tie"))
    (multiple-value-bind (chosen _)
        (attention-choose (list c-new c-old c-sal) (+ t0 10) :policies pmap)
      (declare (ignore _))
      (is (equal (focus-candidate-id chosen) "c-sal") "higher salience beats equal priority"))
    (multiple-value-bind (chosen _)
        (attention-choose (list c-new c-old c-sal c-top) (+ t0 10) :policies pmap)
      (declare (ignore _))
      (is (equal (focus-candidate-id chosen) "c-top") "higher policy priority beats lower policy"))))

(deftest attention-choose-enforces-cost-limit-and-budget-fn
  (with-temp-kernel (k :agent-id "attn-budget-test")
    (let* ((t0 3980000000)
           (p-cap (make-focus-policy :name "synth-capped" :priority 80 :cost-limit 0.05d0))
           (p-dyn (make-focus-policy :name "synth-dyn" :priority 70
                                     :budget-fn (lambda (kern cand pol now)
                                                  (declare (ignore kern cand pol now))
                                                  (values nil "quota-paused"))))
           (p-ok (make-focus-policy :name "synth-ok" :priority 30 :cost-limit 0.10d0))
           (pmap (%synth-policy-map p-cap p-dyn p-ok))
           (c-exp (make-focus-candidate :id "expensive" :policy-ref "synth-capped"
                                        :cost-estimate 0.25d0 :submitted-at t0))
           (c-dyn (make-focus-candidate :id "paused" :policy-ref "synth-dyn"
                                        :cost-estimate 0.01d0 :submitted-at t0))
           (c-cheap (make-focus-candidate :id "cheap" :policy-ref "synth-ok"
                                          :cost-estimate 0.02d0 :submitted-at t0)))
      (multiple-value-bind (chosen deferred)
          (attention-choose (list c-exp c-dyn c-cheap) (+ t0 2) :policies pmap :kernel k)
        (is (and chosen (equal (focus-candidate-id chosen) "cheap"))
               "in-budget candidate wins while over-budget candidates are deferred")
        (let ((d-exp (find "expensive" deferred :key (lambda (d) (getf d :id)) :test #'equal))
              (d-dyn (find "paused" deferred :key (lambda (d) (getf d :id)) :test #'equal)))
          (is (equal (getf d-exp :reason) "cost-limit") "static cost-limit enforced")
          (is (equal (getf d-dyn :reason) "quota-paused") "dynamic budget-fn reason preserved"))))))

(deftest attention-deferred-report-exposes-starvation-state
  (with-temp-kernel (k :agent-id "attn-report-test")
    (let* ((t0 3980000000)
           (c-unk (make-focus-candidate :id "orphan-1" :policy-ref "no-such-policy"
                                        :submitted-at t0)))
      (multiple-value-bind (chosen deferred)
          (attention-choose (list c-unk) (+ t0 42) :policies (%synth-policy-map))
        (is (null chosen) "unknown policy never starts")
        (record-attention-deferred k deferred)
        (let* ((report (attention-deferred-report k))
               (row (first report)))
          (is (= 1 (length report)) "deferred report holds recorded item")
          (is (equal (obj-get row "id") "orphan-1") "report exposes candidate id")
          (is (equal (obj-get row "reason") "unknown-policy") "report exposes deferral reason")
          (is (= 42 (obj-get row "waited_s")) "report exposes wait seconds"))))))

(deftest candidate-source-registry-collects-and-cleans-up
  (with-temp-kernel (k :agent-id "attn-source-test")
    (let ((t0 3980000000))
      (unwind-protect
           (progn
             (define-candidate-source "synth-test-src" (kern now)
               (declare (ignore kern))
               (list (make-focus-candidate :id "from-src-1" :policy-ref "synth-p"
                                           :submitted-at now)))
             (let ((cands (collect-focus-candidates k :now t0)))
               (is (find "from-src-1" cands :key #'focus-candidate-id :test #'equal)
                      "registered candidate source contributes generic focus-candidate")))
        (unregister-candidate-source "synth-test-src")))))

(deftest attention-choose-coalesces-same-key-and-absorbs-siblings
  (with-temp-kernel (k :agent-id "attn-coalesce-test")
    (let* ((t0 3980000000)
           (absorbed-ids '())
           (p-talk (make-focus-policy :name "synth-talk" :priority 80))
           (pmap (%synth-policy-map p-talk))
           (c1 (make-focus-candidate :id "m1" :policy-ref "synth-talk"
                                     :coalesce-key "place:thread-1"
                                     :priority 10 :submitted-at t0
                                     :on-absorb-fn (lambda (kern sib)
                                                     (declare (ignore kern))
                                                     (push (focus-candidate-id sib) absorbed-ids))))
           (c2 (make-focus-candidate :id "m2" :policy-ref "synth-talk"
                                     :coalesce-key "place:thread-1"
                                     :priority 20 :submitted-at (+ t0 1)
                                     :on-absorb-fn (lambda (kern sib)
                                                     (declare (ignore kern))
                                                     (push (focus-candidate-id sib) absorbed-ids))))
           (c3 (make-focus-candidate :id "m3" :policy-ref "synth-talk"
                                     :coalesce-key "place:thread-1"
                                     :priority 10 :submitted-at (+ t0 2)
                                     :on-absorb-fn (lambda (kern sib)
                                                     (declare (ignore kern))
                                                     (push (focus-candidate-id sib) absorbed-ids))))
           (c-other (make-focus-candidate :id "other-1" :policy-ref "synth-talk"
                                          :coalesce-key "place:thread-2"
                                          :priority 5 :submitted-at t0
                                          :on-absorb-fn (lambda (kern sib)
                                                          (declare (ignore kern))
                                                          (push (focus-candidate-id sib) absorbed-ids)))))
      (multiple-value-bind (chosen deferred)
          (attention-choose (list c1 c2 c3 c-other) (+ t0 3) :policies pmap :kernel k)
        (is (and chosen (equal "m2" (focus-candidate-id chosen)))
            "highest-priority candidate in coalesce-key group wins")
        (is (= 2 (length (focus-candidate-absorbed chosen)))
            "both same-key siblings are attached as absorbed")
        (attention-absorb-siblings k chosen)
        (is (and (member "m1" absorbed-ids :test #'equal)
                 (member "m3" absorbed-ids :test #'equal)
                 (not (member "other-1" absorbed-ids :test #'equal)))
            "on-absorb-fn fires only for same-key siblings, never other places")
        (let ((d-other (find "other-1" deferred :key (lambda (d) (getf d :id)) :test #'equal)))
          (is (equal "outranked" (getf d-other :reason))
              "candidate from another coalesce-key stays outranked, not coalesced"))))))

(deftest attention-choose-enforces-settle-cooldown-and-bypass
  (with-temp-kernel (k :agent-id "attn-cooldown-test")
    (attention-reset-settled k)
    (let* ((t0 3980000000)
           (absorbed-ids '())
           (p-talk (make-focus-policy :name "synth-talk" :priority 80 :settle-cooldown-s 4))
           (pmap (%synth-policy-map p-talk))
           (c-peer (make-focus-candidate :id "peer-1" :policy-ref "synth-talk"
                                         :coalesce-key "place:thread-1"
                                         :bypass-cooldown-p nil
                                         :priority 10 :submitted-at (+ t0 1)
                                         :on-absorb-fn (lambda (kern sib)
                                                         (declare (ignore kern))
                                                         (push (focus-candidate-id sib) absorbed-ids))))
           (c-direct (make-focus-candidate :id "direct-1" :policy-ref "synth-talk"
                                           :coalesce-key "place:thread-1"
                                           :bypass-cooldown-p t
                                           :priority 20 :submitted-at (+ t0 2))))
      (record-attention-settled k "place:thread-1" :now t0)
      ;; At t0 + 2: peer-only candidate waits for settle cooldown.
      (multiple-value-bind (chosen deferred)
          (attention-choose (list c-peer) (+ t0 2) :policies pmap :kernel k)
        (is (null chosen) "non-bypass candidate waits during settle-cooldown")
        (is (equal "settle-cooldown:place:thread-1" (getf (first deferred) :reason))
            "settle-cooldown reason recorded"))
      ;; At t0 + 2 with direct bypass candidate: direct wins AND absorbs cooldown-deferred sibling.
      (multiple-value-bind (chosen _)
          (attention-choose (list c-peer c-direct) (+ t0 2) :policies pmap :kernel k)
        (declare (ignore _))
        (is (and chosen (equal "direct-1" (focus-candidate-id chosen)))
            "bypass-cooldown candidate runs immediately")
        (attention-absorb-siblings k chosen)
        (is (member "peer-1" absorbed-ids :test #'equal)
            "bypass winner absorbs cooldown-deferred sibling from same place"))
      ;; At t0 + 4: cooldown has elapsed, peer candidate is eligible.
      (multiple-value-bind (chosen _)
          (attention-choose (list c-peer) (+ t0 4) :policies pmap :kernel k)
        (declare (ignore _))
        (is (and chosen (equal "peer-1" (focus-candidate-id chosen)))
            "peer candidate becomes eligible once settle-cooldown elapses")))))

(deftest attention-choose-absorbs-candidates-covered-by-watermark
  (with-temp-kernel (k :agent-id "attn-watermark-test")
    (attention-reset-settled k)
    (let* ((t0 3980000000)
           (absorbed-ids '())
           (p-talk (make-focus-policy :name "synth-talk" :priority 80 :settle-cooldown-s 4))
           (pmap (%synth-policy-map p-talk))
           (c-old (make-focus-candidate :id "seen-in-ctx" :policy-ref "synth-talk"
                                        :coalesce-key "place:thread-1"
                                        :bypass-cooldown-p t
                                        :submitted-at (+ t0 1)
                                        :on-absorb-fn (lambda (kern sib)
                                                        (declare (ignore kern))
                                                        (push (focus-candidate-id sib) absorbed-ids))))
           (c-new (make-focus-candidate :id "after-ctx" :policy-ref "synth-talk"
                                        :coalesce-key "place:thread-1"
                                        :bypass-cooldown-p t
                                        :submitted-at (+ t0 5))))
      ;; Turn finished at t0 + 6, having built its context at t0 + 2.
      (record-attention-settled k "place:thread-1" :now (+ t0 6) :watermark (+ t0 2))
      (multiple-value-bind (chosen deferred covered)
          (attention-choose (list c-old) (+ t0 6) :policies pmap :kernel k)
        (is (null chosen) "candidate already in context at watermark never spawns a duplicate turn")
        (is (= 1 (length covered)) "covered candidate returned for cleanup")
        (is (equal "already-covered:place:thread-1" (getf (first deferred) :reason)))
        (attention-absorb-list k covered)
        (is (member "seen-in-ctx" absorbed-ids :test #'equal)
            "on-absorb-fn clears covered candidate"))
      ;; A line arriving AFTER context watermark (+ t0 5 > + t0 2) still runs.
      (multiple-value-bind (chosen deferred covered)
          (attention-choose (list c-new) (+ t0 6) :policies pmap :kernel k)
        (declare (ignore deferred))
        (is (and chosen (equal "after-ctx" (focus-candidate-id chosen)))
            "candidate arriving after watermark is not absorbed")
        (is (null covered) "post-watermark candidate is not in covered list")))))

(run-suite "mind-loop-attention")
