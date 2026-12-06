(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)

;;; Current-situation projection (one-loop stage 2):
;;; - Pure fold/decay with explicit NOW and zero mutation
;;; - Closed-field situation-pending (omitting open-questions) + mark-taken
;;; - Fail-closed situation-hearers (including mid-focus guest/company-mode presence)
;;; - Heartbeat gap closes stale episodes, pending items, and marks presence stale
;;; - Internal perceptor evaluation on (situation-ingest kernel percept nil)

(deftest situation-fold-is-pure-and-maps-bus-percepts
  (let* ((t0 3980000000)
         (s0 (make-empty-situation :world-epoch "b1"))
         (p-arrive (obj "observation_id" "room:arrived:op:1"
                        "receptor" "room" "kind" "arrived" "place" "room"
                        "source_tier" "household" "wants_attention" :false
                        "occurred_at" (iso8601 t0) "world_epoch" "b1"
                        "measurement" (obj "from" "operator" "name" "Op" "from_role" "operator")))
         (p-heard (obj "observation_id" "room:line:1"
                       "receptor" "room" "kind" "heard" "place" "room"
                       "source_tier" "household" "wants_attention" t
                       "occurred_at" (iso8601 (+ t0 2)) "world_epoch" "b1"
                       "measurement" (obj "from" "operator" "name" "Op" "from_role" "operator")
                       "text_ref" "heard:10"))
         (p-peer (obj "observation_id" "room:line:2"
                      "receptor" "room" "kind" "heard" "place" "room"
                      "source_tier" "household" "wants_attention" :false
                      "occurred_at" (iso8601 (+ t0 3)) "world_epoch" "b1"
                      "measurement" (obj "from" "aria" "name" "Aria" "from_role" "peer")
                      "text_ref" "heard:11"))
         (p-mail (obj "observation_id" "mail:acct:99"
                      "receptor" "mail" "kind" "arrived" "place" "mail"
                      "source_tier" "outside" "wants_attention" :false
                      "occurred_at" (iso8601 (+ t0 4)) "world_epoch" "b1"
                      "measurement" (obj "account" "acct" "bulk" t)
                      "text_ref" "mail:99"))
         (s1 (situation-fold s0 p-arrive nil t0))
         (s2 (situation-fold s1 p-heard nil (+ t0 2)))
         (s3 (situation-fold s2 p-peer nil (+ t0 3)))
         (s4 (situation-fold s3 p-mail nil (+ t0 4))))
    (is (null (pai-v3.mind::situation-state-pending s0)) "pure fold never mutates input state")
    (is (= 1 (length (pai-v3.mind::situation-state-pending s1))))
    (is (= 4 (length (pai-v3.mind::situation-state-pending s4))))
    (let ((addressed (find "room:line:1" (pai-v3.mind::situation-state-pending s4)
                           :key (lambda (x) (getf x :ref)) :test #'equal))
          (spoken (find "room:line:2" (pai-v3.mind::situation-state-pending s4)
                        :key (lambda (x) (getf x :ref)) :test #'equal))
          (mail (find "mail:acct:99" (pai-v3.mind::situation-state-pending s4)
                      :key (lambda (x) (getf x :ref)) :test #'equal)))
      (is (equal "addressed" (getf addressed :kind)))
      (is (equal "heard:10" (getf addressed :text-ref)))
      (is (eq t (getf addressed :wants-attention)))
      (is (equal "spoken-near" (getf spoken :kind)))
      (is (eq :false (getf spoken :wants-attention)))
      (is (equal "arrival" (getf mail :kind)))
      (is (equal "outside" (getf mail :from-tier)))
      (is (< (getf mail :salience) 0.30d0) "bulk mail gets low salience"))))

(deftest situation-hearers-fails-closed-and-tracks-mid-focus-presence
  (with-clock
    (with-temp-kernel (k)
      (clrhash pai-v3.mind::*situations*)
      ;; Unknown place fails closed to outside
      (let ((h0 (situation-hearers k "room")))
        (is (equal "outside" (obj-get h0 "tier")))
        (is (null (obj-get h0 "members"))))
      ;; Household members arrive -> household
      (situation-ingest k (obj "observation_id" "r:a1" "receptor" "room" "kind" "arrived"
                               "place" "room" "source_tier" "household"
                               "measurement" (obj "from" "operator" "name" "Op" "from_role" "operator")))
      (situation-ingest k (obj "observation_id" "r:a2" "receptor" "room" "kind" "arrived"
                               "place" "room" "source_tier" "household"
                               "measurement" (obj "from" "aria" "name" "Aria" "from_role" "peer")))
      (let ((h1 (situation-hearers k "room")))
        (is (equal "household" (obj-get h1 "tier")))
        (is (= 2 (length (obj-get h1 "members")))))
      ;; Angel stage-2 test: company-mode / guest presence percept flips tier to outside mid-focus
      (situation-ingest k (obj "observation_id" "r:p1" "receptor" "room" "kind" "presence"
                               "place" "room" "source_tier" "outside"
                               "measurement" (obj "from" "guest-1" "name" "Visitor"
                                                  "from_role" "guest" "tier" "outside" "present" t)))
      (is (equal "outside" (obj-get (situation-hearers k "room") "tier"))
          "outside presence immediately drops hearer tier to outside")
      ;; Guest leaves -> household restored
      (situation-ingest k (obj "observation_id" "r:p2" "receptor" "room" "kind" "presence"
                               "place" "room" "source_tier" "outside"
                               "measurement" (obj "from" "guest-1" "present" :false)))
      (is (equal "household" (obj-get (situation-hearers k "room") "tier"))
          "leaving guest restores household tier"))))

(deftest situation-open-questions-omitted-from-pending-and-resolved-by-speech
  (with-clock
    (with-temp-kernel (k)
      (clrhash pai-v3.mind::*situations*)
      (let ((t0 (now)))
        ;; Escalated external back bump attaches open question in render, NOT in pending
        (situation-ingest k (obj "observation_id" "r:b1" "receptor" "room" "kind" "bumped"
                                 "place" "room" "source_tier" "household"
                                 "occurred_at" (iso8601 t0)
                                 "measurement" (obj "from" "aria" "name" "Aria"
                                                    "from_role" "peer" "part" "back"
                                                    "quality" "bump" "self_moved" :false))
                          :escalate :now t0)
        (let ((pend (situation-pending k :place "room" :now t0))
              (rendered (situation-render k :place "room" :now t0)))
          (is (= 1 (length pend)))
          (is (equal "contact" (obj-get (first pend) "kind")))
          (is (not (find "open-question" pend :key (lambda (o) (obj-get o "kind")) :test #'equal))
              "open-question must never appear in situation-pending")
          (is (search "open_question: contact-intent" rendered)
              "open question renders in situation-render"))
        ;; Speech from Aria cheaply resolves the open question without a model
        (situation-ingest k (obj "observation_id" "r:h1" "receptor" "room" "kind" "heard"
                                 "place" "room" "source_tier" "household"
                                 "occurred_at" (iso8601 (+ t0 5))
                                 "measurement" (obj "from" "aria" "name" "Aria" "from_role" "peer")
                                 "text_ref" "heard:55")
                          nil :now (+ t0 5))
        (let ((rendered2 (situation-render k :place "room" :now (+ t0 5)))
              (counts (perceptor-decision-counts k :name "tactile")))
          (is (null (search "open_question:" (or rendered2 "")))
              "speech from Aria resolves the open question")
          (is (>= (obj-get counts "resolved_without_model") 1)
              "resolved-without-model outcome recorded on perceptor"))))))

(deftest situation-mark-taken-and-heartbeat-gap-decay
  (with-clock
    (with-temp-kernel (k)
      (clrhash pai-v3.mind::*situations*)
      (let ((t0 (now)))
        (situation-ingest k (obj "observation_id" "r:line:7" "receptor" "room" "kind" "heard"
                                 "place" "room" "source_tier" "household" "wants_attention" t
                                 "occurred_at" (iso8601 t0)
                                 "measurement" (obj "from" "operator" "name" "Op" "from_role" "operator")
                                 "text_ref" "heard:7")
                          nil :now t0)
        (situation-ingest k (obj "observation_id" "mail:1" "receptor" "mail" "kind" "arrived"
                                 "place" "mail" "source_tier" "outside"
                                 "occurred_at" (iso8601 t0)
                                 "measurement" (obj "account" "a" "bulk" :false)
                                 "text_ref" "mail:1")
                          nil :now t0)
        (is (= 1 (length (situation-pending k :place "room" :now t0))))
        (is (= 2 (length (situation-pending k :now t0))))
        ;; Mark taken removes it permanently from pending
        (is (situation-mark-taken k "r:line:7"))
        (is (null (situation-pending k :place "room" :now t0)))
        ;; Re-ingesting the same ref does not re-offer it
        (situation-ingest k (obj "observation_id" "r:line:7" "receptor" "room" "kind" "heard"
                                 "place" "room" "source_tier" "household" "wants_attention" t
                                 "occurred_at" (iso8601 (+ t0 1))
                                 "measurement" (obj "from" "operator" "name" "Op" "from_role" "operator")
                                 "text_ref" "heard:7")
                          nil :now (+ t0 1))
        (is (null (situation-pending k :place "room" :now (+ t0 1)))
            "taken ref is never offered twice")
        ;; Heartbeat gap clears stale pending items and fails hearers closed to outside
        (is (equal "household" (obj-get (situation-hearers k "room") "tier")))
        (situation-tick k :now (+ t0 600)
                          :gap (obj "kind" "suspended"
                                    "from" (iso8601 (+ t0 10))
                                    "to" (iso8601 (+ t0 590))
                                    "seconds" 580))
        (is (null (situation-pending k :now (+ t0 600)))
            "stale pending items before heartbeat gap are cleared")
        (is (equal "outside" (obj-get (situation-hearers k "room") "tier"))
            "stale room presence after heartbeat gap fails closed to outside")))))

(deftest situation-ingest-runs-perceptor-internally-when-verdict-nil
  (with-clock
    (with-temp-kernel (k)
      (clrhash pai-v3.mind::*situations*)
      (bt:with-lock-held (pai-v3.mind::*perceptor-last-escalate-lock*)
        (clrhash pai-v3.mind::*perceptor-last-escalate*))
      (let ((t0 (now)))
        ;; First external touch with nil verdict -> perceptor escalates
        (situation-ingest k (obj "observation_id" "r:t1" "receptor" "room" "kind" "touched"
                                 "place" "room" "source_tier" "household"
                                 "occurred_at" (iso8601 t0)
                                 "measurement" (obj "from" "operator" "name" "Op"
                                                    "from_role" "operator" "part" "shoulder"
                                                    "quality" "gentle" "self_moved" :false))
                          nil :now t0)
        ;; Second rapid touch within cooldown -> perceptor returns somatic-only
        (situation-ingest k (obj "observation_id" "r:t2" "receptor" "room" "kind" "touched"
                                 "place" "room" "source_tier" "household"
                                 "occurred_at" (iso8601 (+ t0 2))
                                 "measurement" (obj "from" "operator" "name" "Op"
                                                    "from_role" "operator" "part" "shoulder"
                                                    "quality" "gentle" "self_moved" :false))
                          nil :now (+ t0 2))
        (let* ((pend (situation-pending k :place "room" :now (+ t0 2)))
               (c1 (find "r:t1" pend :key (lambda (o) (obj-get o "ref")) :test #'equal))
               (c2 (find "r:t2" pend :key (lambda (o) (obj-get o "ref")) :test #'equal)))
          (is (equal "escalate" (obj-get c1 "verdict")) "first touch escalated by internal perceptor")
          (is (eq t (obj-get c1 "wants_attention")))
          (is (equal "somatic-only" (obj-get c2 "verdict")) "second rapid touch attenuated to somatic-only")
          (is (eq :false (obj-get c2 "wants_attention"))))))))

(run-suite "mind-situation")
