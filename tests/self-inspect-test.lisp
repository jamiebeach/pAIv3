(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)
(use-package '#:pai-v3.self)

;;; Inspection from inside (bead v3-clp.13, spec §16.6).

(defun inspect-tool (k &rest args)
  (funcall (pai-v3.mind::tool-run (gethash "inspect" pai-v3.mind::*tools*))
           k 1 (apply #'obj args)))

(deftest overview-lists-every-projection
  (with-temp-kernel (k)
    (let ((text (inspect-tool k "what" "overview")))
      (is (search "Ledger head" text))
      (is (search "settings (inline, pure, v1): ready" text))
      (is (search "live_changes" text)))))

(deftest rows-are-bounded-and-checked
  (with-temp-kernel (k)
    (change-setting k "self.eval_seconds" 20 :origin (obj "principal_type" "operator"))
    (is (search "self.eval_seconds" (inspect-tool k "what" "rows" "name" "settings")))
    (is (search "self.eval_seconds"
                (inspect-tool k "what" "rows" "name" "settings" "column" "name" "value" "self.eval_seconds")))
    (is (search "has no column" (inspect-tool k "what" "rows" "name" "settings" "column" "x; DROP TABLE settings")))
    (is (search "has no table" (inspect-tool k "what" "rows" "name" "settings" "table" "pai_events"))
        "the ledger and other projections' tables are out of reach")
    (is (search "credentials" (inspect-tool k "what" "rows" "name" "auth")))
    (is (search "no projection" (inspect-tool k "what" "rows" "name" "nope")))))

(deftest digests-follow-the-rows
  (with-temp-kernel (k)
    (let ((before (projection-digest k "settings")))
      (is (search "digest" (inspect-tool k "what" "digest" "name" "auth")) "credential tables still have digests")
      (change-setting k "self.eval_seconds" 30 :origin (obj "principal_type" "operator"))
      (is (string/= before (projection-digest k "settings")))
      (is (= 1 (gethash "settings" (projection-counts k "settings")))))))

(deftest quarantine-and-live-changes-are-visible
  (with-temp-kernel (k)
    (is (search "Nothing is quarantined" (inspect-tool k "what" "quarantine")))
    (lisp-eval k 1 "(defun shout (s) (string-upcase s))")
    (is (search "SHOUT (skill" (inspect-tool k "what" "live_changes")))))

(deftest failures-are-tallied-beyond-the-five-shown
  ;; Bead v3-vpp: a pattern older than the latest five was out of sight.
  (with-temp-kernel (k)
    (dotimes (i 6)
      (append! k "provider.call.failed" (obj "profile" "graph" "model" "m" "class" "model" "status" 200
                                             "reason" "empty response (finish: length · 8192 completion tokens)"
                                             "milliseconds" 1)))
    (append! k "provider.call.failed" (obj "profile" "graph" "model" "m" "class" "model" "status" 200
                                           "reason" "empty response (finish: error · 6148 completion tokens, 6144 reasoning · 24,256 reasoning characters streamed)"
                                           "milliseconds" 1))
    (append! k "provider.call.failed" (obj "profile" "chat" "model" "m" "class" "model" "status" 200
                                           "reason" "empty response (finish: stop · 59 completion tokens, 0 reasoning · 0 reasoning characters streamed)"
                                           "milliseconds" 1))
    (dotimes (i 5)
      (append! k "provider.call.failed" (obj "profile" "chat" "model" "m" "class" "transient" "status" 0
                                             "reason" "transport: timeout" "milliseconds" 1)))
    (dotimes (i 3)
      (append! k "provider.call.completed" (obj "profile" "graph" "model" "m" "estimated_prompt_tokens" 1 "prompt_tokens" 1
                                                "completion_tokens" 1 "prompt_chars" 1 "microusd" 1 "milliseconds" 1)))
    (let ((text (inspect-tool k "what" "failures")))
      (is (search "graph 3" text) "worked calls are counted per profile")
      (is (search "Last 13 failed calls, since" text))
      (is (search "Calls that worked over the same days" text) "the rate's denominator is shown")
      (is (search "graph out of room (reasoning) ×7" text) "a burn ended with finish error is still a burn")
      (is (search "chat empty ×1" text) "an empty reply that was not reasoning stays empty")
      (is (search "chat transient ×5" text)))
    (let ((fixed (inspect-tool k "what" "failures" "since" "2099-01-01")))
      (is (search "0 failed calls, since 2099-01-01, by profile and kind: none" fixed)
          "a fixed span counts only from its day"))))

(deftest the-settings-tool-says-who-changed-a-setting-and-when
  ;; Beta and Alpha, 2026-11-15: a bare "(changed)" could not tell "I chose"
  ;; from "someone chose for me" (bead v3-baw.1.3).
  (with-temp-kernel (k)
    (let ((read (lambda () (funcall (pai-v3.mind::tool-run (gethash "settings" pai-v3.mind::*tools*)) k nil (obj "about" "time.zone")))))
      (is (not (search "changed" (funcall read))) "never changed: nothing claimed")
      (change-setting k "time.zone" "America/Toronto" :origin (obj "principal_type" "operator"))
      (is (search "(changed by the operator, " (funcall read)))
      (is (equal "the operator" (first (pai-v3.mind:setting-change k "time.zone")))))))

(deftest my-own-events-are-counted-never-shown
  ;; Alpha, v3-lhw: a check that records each run as an event had no way to be read back.
  (with-temp-kernel (k)
    (let ((run (pai-v3.mind::tool-run (gethash "inspect" pai-v3.mind::*tools*))))
      (append! k "browser.closed" (obj "reason" "idle"))
      (append! k "browser.closed" (obj "reason" "idle"))
      (append! k "browser.closed" (obj "reason" "explicit" "detail" "SECRET-DETAIL"))
      (let ((r (funcall run k nil (obj "what" "events" "name" "browser.closed" "by" "reason"))))
        (is (search "browser.closed in the last 24 hours" r))
        (is (search ": 3, by reason: idle 2; explicit 1." r) "counted by the field's value")
        (is (not (search "SECRET-DETAIL" r)) "never the payload"))
      (is (search ": 3:" (funcall run k nil (obj "what" "events" "name" "browser.closed"))) "or all together")
      (let ((none (funcall run k nil (obj "what" "events" "name" "voice.heard.judged"))))
        (is (search "None: no voice.heard.judged events" none))
        (is (search "in the last 24 hours" none) "the default window is said, so its bound is not read as a hit"))
      (is (search "needs name" (funcall run k nil (obj "what" "events"))))
      (is (search ": 3:" (funcall run k nil (obj "what" "events" "name" "browser.closed" "by" "reason') OR 1=1 --")))
          "a field name that is not a plain word is ignored, not run"))))

(deftest my-drive-reliefs-are-read-by-path
  ;; Bead v3-pqo (Alpha, 2026-11-21): drive.satisfied is written only by feel, so
  ;; counting it read "appreciation never moved" while appraisal had relieved it.
  (with-temp-kernel (k)
    (let ((run (pai-v3.mind::tool-run (gethash "inspect" pai-v3.mind::*tools*))))
      ;; An operator turn not appraised semantically: connection, and thanks-words.
      (receive-turn k :channel "web" :audience "operator" :speaker "operator" :text "thanks, that helped"
                      :origin (obj "principal_type" "operator"))
      ;; An applied appraisal that relieved appreciation, as its seen row points to it.
      (append! k "affect.appraisal.finished" (obj "source_key" "turn:1" "source_id" 1 "status" "applied" "reason" "ok" "changes" (obj) "triggers" (obj)
                                                  "satisfactions" (obj "appreciation" 0.5d0 "connection" 0.3d0)))
      ;; A second sighting of the same appraisal is not a second relief.
      (append! k "affect.appraisal.finished" (obj "source_key" "turn:1" "source_id" 1 "status" "applied" "reason" "again" "changes" (obj) "triggers" (obj)
                                                  "satisfactions" (obj "appreciation" 0.5d0)))
      ;; Not applied: no relief.
      (append! k "affect.appraisal.finished" (obj "source_key" "turn:2" "source_id" 2 "status" "failed" "reason" "timeout" "changes" (obj) "triggers" (obj)
                                                  "satisfactions" (obj "appreciation" 0.5d0)))
      ;; A turn appraised semantically: its thanks are the appraisal's to judge, never counted as thanks-words.
      (append! k "turn.received" (obj "channel" "web" "audience" "operator" "speaker" "operator" "text" "thanks so much"
                                      "origin" (obj "principal_type" "operator") "semantic_affect" t))
      (append! k "drive.satisfied" (obj "drive" "curiosity"))
      (append! k "forum.posted" (obj "msg_id" "m1" "thread_id" "t1" "author_id" "operator" "author_name" "operator"
                                     "text" "Lovely work" "ts" 1))
      (let ((r (funcall run k nil (obj "what" "reliefs"))))
        (is (search "appreciation: " r) "appreciation shows")
        (is (search "appraisal 1" (subseq r (search "appreciation: " r))) "relieved once by appraisal, not counted again on a second sighting")
        (is (search "thanks-words 1" r) "and by the operator's thanks in a turn not appraised; a semantic turn's thanks are not counted (the guard)")
        (is (search "connection: " r))
        (is (search "now " r) "the live value is shown beside the stored one")
        (is (search "do not add up" r) "and the counts are said to be events, not amounts")
        (is (search "curiosity: feel 1" r) "feel, the one path that writes drive.satisfied")
        (is (search "operator's post 1" r) "a forum post from operator relieves connection")
        (is (search "operator turn 1" r))
        (is (search "Each drive now, and the value stored" r) "and each dial, live and as stored")))))

(deftest what-i-carried-is-scored-by-what-became-of-it
  ;; v3-j2u.8: the hand-off bench, from the carry record alone.
  (with-clock (at-hour 12)
    (with-temp-kernel (k)
      (let ((run (pai-v3.mind::tool-run (gethash "inspect" pai-v3.mind::*tools*))))
        (flet ((add (what &rest keys) (apply #'pai-v3.mind::carry-add k :what what :why "test" keys)))
          (let ((done (add "Send the invoice" :by "operator"))
                (dropped (add "Book the venue" :by "operator")))
            (add "Watch Beta's pastry video" :by "agent" :consider-at (iso8601 (+ (now) 3600)))          ; due in an hour
            (add "Check the backup on Monday" :by "agent" :consider-at (iso8601 (+ (now) (* 72 3600))))  ; due in three days
            (pai-v3.mind::carry-close k done "done" "sent")
            (pai-v3.mind::carry-close k dropped "dropped" "no longer needed")))
        (advance (* 24 3600))                       ; a day later: the first is long past due, the other not yet
        (let ((r (funcall run k nil (obj "what" "handoff"))))
          (is (search "4 items" r))
          (is (search "acted 1, dropped 1, lapsed 1, waiting 1" r) "each kind counted")
          (is (search "operator/acted 1" r) "split by the by field")
          (is (search "not who asked for it" r) "which says what it can and cannot tell")
          (is (search "Watch Beta's pastry video" r) "a lapsed one is named")
          (is (search "not whether the gap was lived" r) "and it says what it measures"))))))

(deftest the-drives-can-be-read-from-outside-without-moving-them
  (with-temp-kernel (k)
    (let ((item (first (gethash "items" (pai-v3.api::dev-peek k "affect" 1)))))
      (is (hash-table-p (obj-get item "drives")) "the drives as of now")
      (is (hash-table-p (obj-get item "modulators")))
      (is (integerp (obj-get item "thoughts_last_30m")))
      (is (zerop (or (sql-value (kernel-db k) "SELECT count(*) FROM pai_events WHERE event_type LIKE 'affect.%' OR event_type LIKE 'drive.%' LIMIT 1") 0))
          "and reading them writes nothing"))))

(deftest inspect-residue-reports-provenance-and-audits-bare-drive-ids
  ;; Stage 1 (v3-whh.1): agents can mechanically audit their own affect_residue
  ;; provenance and confirm zero legacy bare message-ID drive targets.
  (with-temp-kernel (k)
    (let ((run (pai-v3.mind::tool-run (gethash "inspect" pai-v3.mind::*tools*))))
      (pai-v3.mind:note-affect-residue k :audience "operator" :sensitivity "operator-only"
                                       :origin-kind "substrate-appraisal"
                                       :direction "valence=+0.08, connection=relieved"
                                       :intensity 0.7d0 :half-life-s 28800
                                       :cause "Sam: \"good drive\"" :source-event-id 42)
      (let ((out (funcall run k nil (obj "what" "residue"))))
        (is (search "1 active row" out))
        (is (search "source #42" out) "names backing source_event_id")
        (is (search "substrate-appraisal" out) "names origin_kind")
        (is (search "good drive" out) "names quoted cause")
        (is (search "Last 24h evaluation tally" out) "reports evaluation/admission tally")
        (is (search "1 admitted); 0 feel moves (0 admitted); 1 total admitted to affect_residue" out)
            "splits admitted count by appraisal vs feel origin")
        (is (search "clean (0 bare message IDs)" out) "reports clean drive targets"))
      (append! k "drive.triggered" (obj "drive" "curiosity" "amount" 0.4d0 "target" "message 8888"))
      (let ((out (funcall run k nil (obj "what" "residue"))))
        (is (search "1 legacy bare ID(s)" out) "flags legacy bare message ID in affect_now")
        (is (search "now=" out) "reports live decayed value alongside stored value")
        (is (search "stored=" out) "reports stored value explicitly")
        (is (search "[undereferenceable #8888]" out) "shows render-time resolution status")))))

(deftest inspect-latency-reports-prompt-tokens-cache-hit-and-split-ttft
  ;; Rev 3 Instrumentation Gate: prompt tokens, cached prefix %, TTFT,
  ;; first-content ms, and total ms reported separately per profile.
  (with-temp-kernel (k)
    (let ((run (pai-v3.mind::tool-run (gethash "inspect" pai-v3.mind::*tools*))))
      (append! k "provider.call.completed"
               (obj "profile" "chat-main" "model" "m-test" "estimated_prompt_tokens" 1000
                    "prompt_tokens" 1000 "completion_tokens" 120 "cached_prompt_tokens" 800
                    "prompt_chars" 4000 "microusd" 50 "milliseconds" 7200
                    "ttft_ms" 1200 "first_content_ms" 5800))
      (append! k "provider.call.completed"
               (obj "profile" "chat-main" "model" "m-test" "estimated_prompt_tokens" 1200
                    "prompt_tokens" 1200 "completion_tokens" 140 "cached_prompt_tokens" 960
                    "prompt_chars" 4800 "microusd" 60 "milliseconds" 9100
                    "ttft_ms" 1600 "first_content_ms" 7400))
      (let ((out (funcall run k nil (obj "what" "latency"))))
        (is (search "chat-main (2 calls)" out) "groups by profile")
        (is (search "prompt_tok p50=1000 p95=1200" out) "reports prompt token percentiles")
        (is (search "cached=80%" out) "reports cached prefix percentage")
        (is (search "ttft_ms p50=1200 p95=1600" out) "reports TTFT separately")
        (is (search "first_content_ms p50=5800 p95=7400" out) "reports first visible content separately from reasoning TTFT")
        (is (search "total_ms p50=7200 p95=9100" out) "reports total call time")))))

(run-suite "self-inspect")
