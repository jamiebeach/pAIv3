(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)

;;; One-loop Stage 4 tests: Situation-driven context assembly + unified
;;; household/outside hearer-tier rule across context, tools, and speech.

(defun %set-loop-context (k val)
  (change-setting k "loop.context" val :origin (obj "principal_type" "operator" "principal_id" "op")))

(defun %ingest-arrival (k who name role tier now-s)
  (situation-ingest k (obj "observation_id" (format nil "room:arrived:~a:~d" who now-s)
                           "receptor" "room" "kind" "arrived" "place" "room"
                           "source_tier" tier "wants_attention" :false
                           "occurred_at" (iso8601 now-s) "world_epoch" "b1"
                           "measurement" (obj "from" who "name" name "from_role" role))
                    nil :now now-s))

(deftest resolve-step-hearer-tier-fails-closed-and-tracks-presence
  (with-temp-kernel (k :agent-id "stage4-tier-test")
    (let ((t0 (now))
          (t-op (list :id 1 :audience "operator" :origin "responding"))
          (t-room (list :id 2 :audience "room:commons" :origin "responding"))
          (t-ext (list :id 3 :audience "external:guest" :origin "responding")))
      (is (equal "household" (resolve-step-hearer-tier k t-op))
          "operator-only thought resolves to household")
      (is (equal "outside" (resolve-step-hearer-tier k t-ext))
          "unknown/external audience fails closed to outside")
      (is (equal "outside" (resolve-step-hearer-tier k t-room))
          "room with unknown presence fails closed to outside")
      (%ingest-arrival k "operator" "Op" "operator" "household" t0)
      (is (equal "household" (resolve-step-hearer-tier k t-room))
          "room with only household present resolves to household")
      (%ingest-arrival k "guest-1" "Visitor" "guest" "outside" (+ t0 1))
      (is (equal "outside" (resolve-step-hearer-tier k t-room))
          "outside guest arriving flips room hearer tier to outside"))))

(deftest step-hearer-tier-keeps-context-and-tool-gates-in-lockstep
  (with-temp-kernel (k :agent-id "stage4-lockstep-test")
    (%set-loop-context k t)
    (let ((t-room (list :id 10 :audience "room:commons" :origin "responding")))
      ;; Under household tier: private slots & household-only-p both open.
      (let ((*step-hearer-tier* "household"))
        (is (pai-v3.mind::slot-audience-allowed-p :concerns "room:commons" k)
            "household tier permits private :concerns slot")
        (is (pai-v3.mind::slot-audience-allowed-p :docket "room:commons" k)
            "household tier permits private :docket slot")
        (is (pai-v3.mind::household-only-p k t-room)
            "tool gate household-only-p reads same step-bound household tier"))
      ;; Under outside tier: BOTH private slots AND tool gate clamp down together.
      (let ((*step-hearer-tier* "outside"))
        (is (null (pai-v3.mind::slot-audience-allowed-p :concerns "room:commons" k))
            "outside tier blocks private :concerns slot")
        (is (null (pai-v3.mind::slot-audience-allowed-p :docket "room:commons" k))
            "outside tier blocks private :docket slot")
        (is (pai-v3.mind::slot-audience-allowed-p :situation "room:commons" k)
            "outside tier still permits :any :situation slot")
        (is (null (pai-v3.mind::household-only-p k t-room))
            "tool gate household-only-p clamps down on same step-bound outside tier")))))

(deftest situation-slot-shows-paused-bookmarks-only-to-household
  (with-temp-kernel (k :agent-id "stage4-sit-slot-test")
    (stream-reset k)
    (%set-loop-context k t)
    (let* ((t0 (now))
           (p (make-focus-policy :name "quiet-think" :priority 40 :preemption-policy :allow))
           (c (make-focus-candidate :id "w1" :policy-ref "quiet-think" :resume-ref "work:55")))
      (%ingest-arrival k "operator" "Op" "operator" "household" t0)
      (stream-start k c p :thought-id 901 :intent "Private tax review" :now t0)
      (stream-request-preempt k "operator-spoke" :now (+ t0 1))
      (stream-ack-preempt k :thought-id 901 :now (+ t0 2))
      (let ((src (gethash :situation pai-v3.mind::*slot-sources*)))
        (let* ((*step-hearer-tier* "household")
               (rows (funcall src k (list :audience "room:commons") 450))
               (text (caar rows)))
          (is (and (stringp text) (search "Private tax review" text))
              "household tier sees paused focus continuity in :situation"))
        (let* ((*step-hearer-tier* "outside")
               (rows (funcall src k (list :audience "room:commons") 450))
               (text (or (caar rows) "")))
          (is (not (search "Private tax review" text))
              "outside tier never sees paused private focus in :situation"))))))

(deftest hearer-tier-speech-gate-refuses-private-speech-when-guest-arrives
  (with-temp-kernel (k :agent-id "stage4-speech-gate-test")
    (%set-loop-context k t)
    (let ((t0 (now))
          (t-room (list :id 20 :audience "room:commons" :origin "responding")))
      (%ingest-arrival k "operator" "Op" "operator" "household" t0)
      (let ((*step-hearer-tier* "household"))
        (is (hearer-tier-speech-allowed-p k t-room :place "room")
            "speech allowed when live hearers remain household")
        ;; Outside guest arrives mid-thought before speaking!
        (%ingest-arrival k "guest-9" "Stranger" "guest" "outside" (+ t0 1))
        (is (null (hearer-tier-speech-allowed-p k t-room :place "room"))
            "speech refused when thought had household context and live hearers changed to outside")))))

(run-suite "mind-loop-context")
