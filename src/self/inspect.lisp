(in-package #:pai-v3.self)

;;; Inspection from inside (spec §16.6; agent doc §14 term 7). One read-only
;;; tool over the agent's own derived state: projection status and cursors,
;;; rows by bounded query, quarantine and degraded entities, live changes,
;;; and the counts and digests that migration verification compares (§9
;;; step 6b). It never reads the ledger, and credential tables show only
;;; their status, counts and digest. One tool keeps the index to one line.

(defun find-projection-p (name)
  (ignore-errors (find-projection name)))

(defun %inspect-overview (kernel)
  (format nil "Ledger head ~d.~%~{~a~^~%~}" (ledger-head kernel)
          (mapcar (lambda (p)
                    (format nil "~a (~a, ~a, v~d): ~a~@[, ~d behind~]~@[, ~d quarantined~]~@[, ~d degraded~]"
                            (obj-get p "name") (obj-get p "kind") (obj-get p "derivation")
                            (obj-get p "version") (obj-get p "status")
                            (let ((b (obj-get p "behind"))) (and b (plusp b) b))
                            (let ((q (obj-get p "quarantined"))) (and (plusp q) q))
                            (let ((d (obj-get p "degraded"))) (and (plusp d) d))))
                  (projections-overview kernel))))

(defun %inspect-quarantine (kernel name)
  (let ((events (quarantined-events kernel :projection name :limit 20))
        (degraded (and name (degraded-entities kernel name :limit 20))))
    (if (or events degraded)
        (format nil "~{~a~^~%~}"
                (append (mapcar (lambda (r) (destructuring-bind (projection event class message attempts) r
                                              (format nil "~a: event ~d, ~a (~d attempts): ~a"
                                                      projection event class attempts message)))
                                events)
                        (mapcar (lambda (r) (format nil "degraded ~a since event ~d: ~a" (first r) (second r) (third r)))
                                degraded)))
        "Nothing is quarantined.")))

(defun %reasoning-burn-p (reason)
  "True when REASON reports an empty reply whose completion tokens were nearly
all reasoning, such as \"6148 completion tokens, 6144 reasoning\"."
  (let ((c (search " completion tokens, " reason)) (r (search " reasoning" reason)))
    (when (and c r (search "empty response" reason))
      (let* ((start (1+ (or (position #\Space reason :end c :from-end t) -1)))
             (completion (ignore-errors (parse-integer reason :start start :end c)))
             (reasoned (ignore-errors (parse-integer reason :start (+ c (length " completion tokens, "))
                                                    :end (search " reasoning" reason :start2 c)))))
        (and completion reasoned (plusp completion) (>= reasoned (* 0.9 completion)))))))

(defun %failure-tally (kernel &optional from)
  "A line counting failed calls by profile and kind, so a pattern older than
the five shown can be seen and checked from inside (bead v3-vpp: 36 of one
agent's last 50 were reasoning burns, none among its latest five). Without
FROM, the last 100; with FROM (a day, YYYY-MM-DD), every failure from that day
on (up to 2000), so a before and an after can be read over fixed spans rather
than a window that drifts back as failures grow rare."
  (let* ((counts (make-hash-table :test 'equal)) (n 0) (since from)
         (ids (latest-event-ids kernel "provider.call.failed" (if from 2000 100)))
         ;; Every id read and still inside the span: the span may hold more than were counted.
         (full nil))
    (dolist (id ids)
      (let* ((e (event-by-id kernel id))
             (p (event-payload e))
             (reason (obj-get p "reason" ""))
             ;; A burn is told by its tokens too: some providers end one with
             ;; finish error, not length (one agent's October deepseek-graph empties).
             (kind (cond ((or (search "finish: length" reason) (%reasoning-burn-p reason)) "out of room (reasoning)")
                         ((search "empty response" reason) "empty")
                         (t (obj-get p "class" "other")))))
        (when (or (null from) (string>= (event-at e) from))
          (when (and from (= (length ids) 2000) (eql id (car (last ids)))) (setf full t))
          (incf n)
          (unless from (setf since (subseq (event-at e) 0 10)))  ; newest first: ends as the oldest day
          (incf (gethash (format nil "~a ~a" (obj-get p "profile" "?") kind) counts 0)))))
    (when (or (plusp n) from)
      ;; Against the calls that worked over the same days: a count that stops
      ;; growing may be a fix or only a quiet spell; a rate tells them apart.
      (let ((ok (sql-rows (kernel-db kernel) "SELECT profile,count(*) FROM cost_calls WHERE day>=?1 GROUP BY profile LIMIT 64" since)))
        (format nil "~:[Last ~d~;~d~]~:[~; or more (the count stopped at 2000)~] failed calls, since ~a~:[ (the oldest of the last 100; give since to fix the span)~;~], by profile and kind: ~:[none~;~:*~{~a~^; ~}~].~@[~%Calls that worked over the same days, by profile: ~{~{~a ~d~}~^; ~}.~]"
                from n full since from
                (sort (loop for k being the hash-keys of counts using (hash-value v)
                            collect (format nil "~a ×~d" k v))
                      #'string<)
                ok)))))

(defun %inspect-failures (kernel &optional since)
  "Recent failed model calls: why, and what the provider actually sent."
  (let ((ids (latest-event-ids kernel "provider.call.failed" 5)))
    (if (null ids)
        "No failed model calls on record."
        (format nil "~@[~a~%~%~]~{~a~^~%~%~}" (%failure-tally kernel since)
                (loop for id in ids
                      for e = (event-by-id kernel id)
                      for p = (event-payload e)
                      for raw = (sql-value (kernel-db kernel) "SELECT response FROM model_captures WHERE call_event_id=?1 LIMIT 1" id)
                      collect (format nil "Call ~d at ~a, ~a (~a): ~a~@[~%What was sent back: ~a~]"
                                      id (event-at e) (obj-get p "model") (obj-get p "class") (obj-get p "reason")
                                      (and raw (if (> (length raw) 3000) (format nil "~a…" (subseq raw 0 3000)) raw))))))))

(defun %inspect-live-changes (kernel)
  (let ((rows (append (live-changes kernel) (live-changes kernel :status "lost-on-restart" :limit 20))))
    (if rows
        (format nil "~{~a~^~%~}"
                (mapcar (lambda (r) (format nil "~a (~a, ~a)" (first r) (second r) (subseq (fourth r) 0 12)))
                        rows))
        "No live changes.")))

(defun %inspect-digest (kernel name)
  (format nil "~a: rows ~a, digest ~a" name
          (json-encode (projection-counts kernel name)) (projection-digest kernel name)))

;;; Counting my own events (Alpha, v3-lhw): a check that records each run as
;;; an event, with no projection of its own, could not be read back from
;;; inside, so "it runs" could only be said, never seen. Counts only: how many
;;; of a type in a span, by one payload field's value. Never the payloads.

(defun %inspect-events (kernel type since by)
  (let* ((given (and (stringp since) (>= (length since) 10)))
         (from (if given since (iso8601 (- (now) 86400))))
         ;; Say what the bound is (Angel, 2026-12-05: with no since, the 24-hour
         ;; lower bound was the only stamp on a "none" line and read as a hit).
         (span (if given (format nil "since ~a" from) (format nil "in the last 24 hours (since ~a)" from)))
         (sql (format nil "SELECT ~a, count(*) FROM pai_events WHERE agent_id=?1 AND event_type=?2 AND occurred_at>=?3 GROUP BY 1 ORDER BY 2 DESC LIMIT 20"
                      (if by "json_extract(event_json, '$.payload.' || ?4)" "'all'")))
         (rows (if by
                   (sql-rows (kernel-db kernel) sql (kernel-agent-id kernel) type from by)
                   (sql-rows (kernel-db kernel) sql (kernel-agent-id kernel) type from))))
    (if (null rows)
        (format nil "None: no ~a events ~a." type span)
        (format nil "~a ~a: ~d~@[, by ~a~]: ~{~{~a ~d~}~^; ~}."
                type span (reduce #'+ rows :key #'second) by
                (mapcar (lambda (r) (list (let ((v (first r))) (if v (%clip-value v) "(none)")) (second r))) rows)))))

;;; Where my drives were relieved, by path (bead v3-pqo; Alpha, 2026-11-21:
;;; counting drive.satisfied read "appreciation never moved" while the
;;; appraisal path had relieved it that morning). Read from the record as it
;;; stands, with no new schema and nothing stored: the affect projection keeps
;;; its version, so no table is dropped and nothing replays at boot. Each path
;;; is read the way the reducer reads it, the semantic_affect guard included,
;;; so history is never re-read under today's rules.

(defun %events-since (db me type from &key (most 20000))
  "(event_json occurred_at) of my TYPE events at or after FROM, newest first.
Pages back over the (agent, type, id) index and stops at the first one older
than FROM, so the cost follows the window, not my whole history (Gemini)."
  (let ((out '()) (before most-positive-fixnum) (n 0))
    (loop
      (let ((rows (sql-rows db "SELECT event_id,event_json,occurred_at FROM pai_events WHERE agent_id=?1 AND event_type=?2 AND event_id<?3 ORDER BY event_id DESC LIMIT 500"
                            me type before)))
        (when (null rows) (return))
        (dolist (r rows)
          (when (or (string< (third r) from) (>= n most)) (return-from %events-since (nreverse out)))
          (push (list (second r) (third r)) out)
          (incf n))
        (setf before (first (car (last rows))))))
    (nreverse out)))

(defun %relief-count (table drive path &optional at)
  (let ((row (or (gethash drive table) (setf (gethash drive table) (list (make-hash-table :test 'equal) nil)))))
    (incf (gethash path (first row) 0))
    (when (and at (or (null (second row)) (string> at (second row)))) (setf (second row) at))))

(defun %inspect-reliefs (kernel since)
  (let* ((db (kernel-db kernel)) (me (kernel-agent-id kernel))
         (from (if (and (stringp since) (>= (length since) 10)) since (iso8601 (- (now) (* 7 86400)))))
         (table (make-hash-table :test 'equal))
         (fleet-self (let ((j (sql-value db "SELECT value_json FROM affect_dials WHERE name='fleet_self' LIMIT 1")))
                       (and j (ignore-errors (json-parse j))))))
    ;; Appraisal: the satisfactions an applied appraisal carried, as the reducer
    ;; applied them (first sight only: the seen row points at that event).
    ;; Newest first over the type index; an event counts when its seen row
    ;; points back at it (keyed lookup), which is the reducer's first sighting.
    (dolist (r (%events-since db me "affect.appraisal.finished" from))
      (let* ((e (ignore-errors (json-parse (first r)))) (p (obj-get e "payload")))
        (when (and (hash-table-p p) (equal "applied" (obj-get p "status")) (hash-table-p (obj-get p "satisfactions"))
                   (eql (obj-get e "id")
                        (sql-value db "SELECT event_id FROM affect_appraisal_seen WHERE source_key=?1 LIMIT 1" (obj-get p "source_key"))))
          (maphash (lambda (drive amount) (when (and (realp amount) (plusp amount)) (%relief-count table drive "appraisal" (second r))))
                   (obj-get p "satisfactions")))))
    ;; Explicit: feel(satisfied=...), the one path that writes drive.satisfied.
    (dolist (r (%events-since db me "drive.satisfied" from))
      (let ((drive (obj-get (obj-get (ignore-errors (json-parse (first r))) "payload") "drive")))
        (when (stringp drive) (%relief-count table drive "feel" (second r)))))
    ;; The operator's own turn, on the path the reducer takes only without semantic appraisal.
    (dolist (r (%events-since db me "turn.received" from))
      (let ((p (obj-get (ignore-errors (json-parse (first r))) "payload")))
        (when (and (hash-table-p p) (equal "operator" (obj-get p "audience")) (not (eq t (obj-get p "semantic_affect"))))
          (%relief-count table "connection" "operator turn" (second r))
          (when (pai-v3.mind::appreciation-p (obj-get p "text" ""))
            (%relief-count table "appreciation" "thanks-words" (second r))))))
    ;; Forum posts: another's post relieves connection (the operator's fully, a crewmate's partly).
    (dolist (r (%events-since db me "forum.posted" from))
      (let* ((p (obj-get (ignore-errors (json-parse (first r))) "payload"))
             (author (and (hash-table-p p) (obj-get p "author_id"))))
        (when (and (stringp author) (not (eq t (obj-get p "migrated"))) (not (equal author fleet-self)))
          (%relief-count table "connection" (if (equal author "operator") "operator's post" "crewmate's post") (second r)))))
    (let ((now-rows (sql-rows db "SELECT name,value,as_of,last_satisfied FROM affect_now WHERE kind='drive' ORDER BY name LIMIT 20")))
      (with-output-to-string (out)
        (format out "Where my drives were relieved since ~a, by path (read from the record; nothing new is stored):~%" from)
        (if (zerop (hash-table-count table))
            (format out "  none on any path~%")
            (loop for drive in (sort (loop for k being the hash-keys of table collect k) #'string<)
                  for (paths last) = (gethash drive table)
                  do (format out "  ~a: ~{~{~a ~d~}~^, ~}; last ~a~%" drive
                             (sort (loop for k being the hash-keys of paths using (hash-value v) collect (list k v)) #'> :key #'second)
                             last)))
        (let ((live (nth-value 1 (pai-v3.mind:affect-now kernel))))
          (format out "Each drive now, and the value stored with its time (a rising drive climbs from the stored value until relieved, so the two differ):~%")
          (if (null now-rows)
              (format out "  no drive rows~%")
              (dolist (r now-rows)
                (destructuring-bind (name value as-of last) r
                  (format out "  ~a: now ~,2f (stored ~,2f as of ~a; last relieved ~a)~%"
                          name (or (gethash name live) value) value as-of (or last "never"))))))
        (format out "The counts are relief events by path, not amounts: each relief takes a share of the dial as it stands, so they compound and do not add up. Paths: appraisal (an applied appraisal's satisfactions), feel (my own feel call: the only path that writes drive.satisfied), operator turn and thanks-words (the operator's turns not appraised semantically), operator's post and crewmate's post (forum).")))))

;;; The hand-off bench (v3-j2u.8 part 1; Alpha's test, Beta's live bench):
;;; what became of what I carried, scored from the carry record alone. A
;;; commitment handed to a future me is acted on (done), dropped with a reason,
;;; lapsed (still open past when it was due), recited (looked at, still open,
;;; not yet due) or waiting. This measures whether obligations cross the gap in
;;; what I do, which is functional continuity: it says nothing about whether the
;;; gap was lived.

(defparameter *handoff-grace-seconds* (* 6 3600) "How long past due an open carry may sit before it counts as lapsed.")

(defun %inspect-handoff (kernel since &key names)
  (let* ((db (kernel-db kernel))
         (from (if (and (stringp since) (>= (length since) 10)) since (iso8601 (- (now) (* 14 86400)))))
         (late (iso8601 (- (now) *handoff-grace-seconds*)))
         (rows (sql-rows db "SELECT id,what,by,state,due_at,consider_at,times_considered,created_at FROM carried_items WHERE created_at>=?1 ORDER BY created_at LIMIT 2000" from))
         (counts (make-hash-table :test 'equal)) (lapsed '()) (unclocked 0))
    (dolist (r rows)
      (destructuring-bind (id what by state due consider times at) r
        (declare (ignore at))
        (let* ((when-due (or due consider))
               (kind (cond ((equal state "done") "acted")
                           ((equal state "dropped") "dropped")
                           ((and when-due (string< when-due late)) "lapsed")
                           ((and (integerp times) (plusp times)) "recited")
                           (t "waiting")))
               (key (format nil "~a/~a" by kind)))
          (when (and (equal state "open") (null when-due)) (incf unclocked))
          (incf (gethash kind counts 0))
          (incf (gethash key counts 0))
          (when (equal kind "lapsed")
            (push (format nil "~a (~a, due ~a): ~a" id by when-due (%clip-value what)) lapsed)))))
    (with-output-to-string (out)
      (format out "What became of what I carried, created since ~a (~d item~:p):~%" from (length rows))
      (if (null rows)
          (format out "  nothing carried in that span~%")
          (progn
            (format out "  ~{~{~a ~d~}~^, ~}~%"
                    (loop for k in '("acted" "dropped" "lapsed" "recited" "waiting")
                          when (gethash k counts) collect (list k (gethash k counts))))
            (format out "  by who wrote the row (the carry's by field: whoever carried it, not who asked for it): ~{~{~a ~d~}~^; ~}~%"
                    (sort (loop for k being the hash-keys of counts using (hash-value v)
                                when (position #\/ k) collect (list k v))
                          #'string< :key #'first))
            (when lapsed (format out "  lapsed:~%~{    ~a~%~}" (reverse lapsed)))
            (when (plusp unclocked)
              (format out "  ~d open item~:p hold~:[s~;~] a condition and no time, so ~:[it~;they~] cannot lapse: lapsed counts only clocked items~%"
                      unclocked (/= unclocked 1) (/= unclocked 1)))))
      (let ((pressure (ignore-errors (pai-v3.mind::render-commitment-pressure kernel :names names))))
        (when pressure (format out "~a~%" pressure)))
      (format out "acted: done; dropped: closed with a reason; lapsed: open more than 6 hours past its due or look-again time; recited: looked at, open, not yet due; waiting: not yet looked at. This is whether obligations cross the gap in what I do, not whether the gap was lived."))))

(defun %clip-value (v)
  (let ((text (princ-to-string v))) (if (> (length text) 60) (concatenate 'string (subseq text 0 57) "...") text)))

(defun %inspect-residue (kernel audience)
  "Mechanical provenance check for Stage 1 (v3-whh.1): lists active affect_residue
rows with event_id, source_event_id, origin_kind, decayed intensity and verbatim
stored cause; reports a 24h evaluation/admission tally so 'nothing crossed
threshold' is distinguishable from a broken write path; and audits live
affect_now drive targets showing both live decayed and stored values."
  (let* ((db (kernel-db kernel))
         (me (kernel-agent-id kernel))
         (aud (if (and (stringp audience) (plusp (length audience))) audience "operator"))
         (items (pai-v3.mind:visible-affect-residue kernel aud :limit 16 :min-intensity 0.08d0))
         (live-drives (nth-value 1 (pai-v3.mind:affect-now kernel)))
         (drive-rows (sql-rows db "SELECT name,value,target FROM affect_now WHERE kind=?1 ORDER BY name LIMIT 20" "drive"))
         (bare-ids (loop for (name stored target) in drive-rows
                         when (pai-v3.mind::%bare-message-id-p target)
                           collect (list name (or (gethash name live-drives) stored) stored target
                                         (pai-v3.mind::%resolve-drive-target db target))))
         (since (iso8601 (- (now) 86400)))
         (applied-appraisals
           (count-if (lambda (r)
                       (let* ((e (ignore-errors (json-parse (first r))))
                              (p (and (hash-table-p e) (obj-get e "payload"))))
                         (and (hash-table-p p) (equal "applied" (obj-get p "status")))))
                     (%events-since db me "affect.appraisal.finished" since :most 500)))
         (feel-moves (length (%events-since db me "affect.moved" since :most 500)))
         (residue-events (%events-since db me "affect.residue.noted" since :most 500))
         (admitted (length residue-events))
         (admitted-appraisal
           (count-if (lambda (r)
                       (let* ((e (ignore-errors (json-parse (first r))))
                              (p (and (hash-table-p e) (obj-get e "payload"))))
                         (and (hash-table-p p) (equal "substrate-appraisal" (obj-get p "origin_kind")))))
                     residue-events))
         (admitted-feel
           (count-if (lambda (r)
                       (let* ((e (ignore-errors (json-parse (first r))))
                              (p (and (hash-table-p e) (obj-get e "payload"))))
                         (and (hash-table-p p) (equal "agent-feel" (obj-get p "origin_kind")))))
                     residue-events)))
    (with-output-to-string (out)
      (format out "Affect residue for ~a (~d active row~:p):~%" aud (length items))
      (if (null items)
          (format out "  none~%")
          (dolist (it items)
            (format out "  #~d (source #~a · ~a · ~a · intensity ~,2f): ~a | cause: ~a~%"
                    (getf it :event-id) (or (getf it :source-event-id) "none")
                    (getf it :origin-kind) (getf it :at) (getf it :intensity)
                    (getf it :direction) (getf it :cause))))
      (format out "Last 24h evaluation tally (since ~a): ~d applied appraisal~:p (~d admitted); ~d feel move~:p (~d admitted); ~d total admitted to affect_residue.~%"
              since applied-appraisals admitted-appraisal feel-moves admitted-feel admitted)
      (format out "Live drive targets audit: ~:[clean (0 bare message IDs)~;~:*~d legacy bare ID(s) in affect_now (values shown as now/stored; dereferenced at render): ~{~{~a now=~,2f stored=~,2f (~a -> ~a)~}~^; ~}~]."
              (and bare-ids (length bare-ids)) bare-ids))))

(defun %percentile (sorted p)
  "Nearest-rank percentile P (0..1) of non-empty ascending numeric list SORTED."
  (when sorted
    (let* ((n (length sorted))
           (idx (min (1- n) (max 0 (1- (ceiling (* p n)))))))
      (nth idx sorted))))

(defun %inspect-latency (kernel since)
  "Instrumentation gate (Rev 3): report prompt tokens, cached prefix tokens,
TTFT (first token), first-content ms, and total call ms separately per profile
so thinking latency never hides behind fast voice audio latency."
  (let* ((db (kernel-db kernel)) (me (kernel-agent-id kernel))
         (from (if (and (stringp since) (>= (length since) 10)) since (iso8601 (- (now) 86400))))
         (by-profile (make-hash-table :test 'equal)))
    (dolist (r (%events-since db me "provider.call.completed" from :most 2000))
      (let* ((e (ignore-errors (json-parse (first r))))
             (p (and (hash-table-p e) (obj-get e "payload")))
             (prof (and (hash-table-p p) (or (obj-get p "profile") (obj-get p "model") "unknown"))))
        (when prof
          (let ((bucket (or (gethash prof by-profile)
                            (setf (gethash prof by-profile)
                                  (list :prompt '() :cached '() :ttft '() :content '() :total '() :n 0)))))
            (incf (getf bucket :n))
            (when (integerp (obj-get p "prompt_tokens")) (push (obj-get p "prompt_tokens") (getf bucket :prompt)))
            (when (integerp (obj-get p "cached_prompt_tokens")) (push (obj-get p "cached_prompt_tokens") (getf bucket :cached)))
            (when (integerp (obj-get p "ttft_ms")) (push (obj-get p "ttft_ms") (getf bucket :ttft)))
            (when (integerp (obj-get p "first_content_ms")) (push (obj-get p "first_content_ms") (getf bucket :content)))
            (when (integerp (obj-get p "milliseconds")) (push (obj-get p "milliseconds") (getf bucket :total)))))))
    (with-output-to-string (out)
      (format out "Model latency & prompt-size baseline since ~a (thinking latency kept separate from voice audio):~%" from)
      (if (zerop (hash-table-count by-profile))
          (format out "  no completed model calls in span~%")
          (dolist (prof (sort (loop for k being the hash-keys of by-profile collect k) #'string<))
            (let* ((b (gethash prof by-profile))
                   (prompts (sort (copy-list (getf b :prompt)) #'<))
                   (cached (sort (copy-list (getf b :cached)) #'<))
                   (ttfts (sort (copy-list (getf b :ttft)) #'<))
                   (contents (sort (copy-list (getf b :content)) #'<))
                   (totals (sort (copy-list (getf b :total)) #'<))
                   (sum-p (reduce #'+ prompts :initial-value 0))
                   (sum-c (reduce #'+ cached :initial-value 0)))
              (format out "  ~a (~d call~:p): prompt_tok p50=~a p95=~a~@[, cached=~d% (~d/~d)~]; ttft_ms p50=~a p95=~a; first_content_ms p50=~a p95=~a; total_ms p50=~a p95=~a~%"
                      prof (getf b :n)
                      (or (%percentile prompts 0.5) "-") (or (%percentile prompts 0.95) "-")
                      (when (and cached (plusp sum-p)) (round (* 100 (/ sum-c sum-p))))
                      (when (and cached (plusp sum-p)) sum-c)
                      (when (and cached (plusp sum-p)) sum-p)
                      (or (%percentile ttfts 0.5) "-") (or (%percentile ttfts 0.95) "-")
                      (or (%percentile contents 0.5) "-") (or (%percentile contents 0.95) "-")
                      (or (%percentile totals 0.5) "-") (or (%percentile totals 0.95) "-"))))))))

(define-tool "inspect"
  :description "Look at my own derived state, read-only. what: overview (every projection's status, cursor and problems), failures (recent failed model calls and what the provider sent back, opening with a tally by profile and kind against calls that worked; since, a day like 2026-11-13, fixes the tally's span so a before and an after compare fairly), flags (how often the provenance check flagged a claim of what I read, checked or saw without naming the record, by site; since as for failures), rows (a projection's rows; give name, and optionally table, column and value), quarantine (events a projection could not apply; optionally name), live_changes (code I defined or repaired in myself with lisp_eval: skills and repairs, and which were lost on restart; not recent ledger events), digest (row counts and a digest of a projection, for verification; give name), events (how many of my own events of one type, name, since a time (default the last day), counted by one payload field, by: counts only, never their content), reliefs (where my drives were relieved since a time (default the last week), counted per drive by path: appraisal, feel, operator turn, thanks-words, forum; and each drive value now), residue (active slow affective residue rows with event_id, source_event_id, origin_kind, decayed intensity and quoted cause, split 24h appraisal/feel admission tally, plus bare message-ID audit on drive targets), latency (prompt tokens, cached prefix %, TTFT ms, first-content ms, and total call ms per profile, kept separate from voice audio latency), continuity (my latest restart receipts: what I booted with, what changed, whether my record checks out against its hashes), handoff (what became of what I carried since a time (default two weeks): acted, dropped, lapsed, recited or waiting, by who asked)."
  :parameters (obj "type" "object"
                   "properties" (obj "what" (obj "type" "string" "enum" (list "overview" "failures" "flags" "rows" "quarantine" "live_changes" "digest" "events" "reliefs" "residue" "latency" "continuity" "handoff"))
                                     "name" (obj "type" "string" "description" "A projection name, from the overview.")
                                     "table" (obj "type" "string")
                                     "column" (obj "type" "string")
                                     "value" (obj "type" "string")
                                     "limit" (obj "type" "integer")
                                     "since" (obj "type" "string" "description" "For failures and flags: count from this day (YYYY-MM-DD). For events: from this day or time.")
                                     "by" (obj "type" "string" "description" "For events: the payload field to count by, such as outcome."))
                   "required" (list "what"))
  :available :operator-trust
  :core '("introspection")
  :run (lambda (kernel id args)
         (let ((name (obj-get args "name")))
           (when (equal name "") (setf name nil))
           (handler-case
               (let ((what (obj-get args "what" "overview")))
                 (cond ((string= what "overview") (%inspect-overview kernel))
                       ((string= what "quarantine") (%inspect-quarantine kernel name))
                       ((string= what "live_changes") (%inspect-live-changes kernel))
                       ((string= what "failures")
                        (let ((since (obj-get args "since")))
                          (%inspect-failures kernel (and (stringp since) (= (length since) 10) since))))
                       ((string= what "flags")
                        (let* ((since (obj-get args "since"))
                               (from (and (stringp since) (= (length since) 10) since))
                               (counts (pai-v3.mind::provenance-flag-counts kernel from)))
                          (format nil "Provenance flags~@[ since ~a~], by site (reply, forum, note; unlabelled: flagged before sites were recorded, by 2026-11-14 02:44 EST; noted, not acted on): ~:[none~;~:*~{~{~a ~d~}~^; ~}~]."
                                  from (mapcar (lambda (c) (list (car c) (cdr c))) counts))))
                       ((string= what "reliefs") (%inspect-reliefs kernel (obj-get args "since")))
                       ((string= what "residue")
                        (%inspect-residue kernel (or (and id (ignore-errors (pai-v3.mind::thought-reading-audience (pai-v3.mind:thought-row kernel id)))) "operator")))
                       ((string= what "latency") (%inspect-latency kernel (obj-get args "since")))
                       ((string= what "continuity") (funcall (find-symbol "CONTINUITY-REPORT" "PAI-V3.API") kernel))
                       ((string= what "handoff") (%inspect-handoff kernel (obj-get args "since")
                                                                  :names (equal "operator" (getf (and id (pai-v3.mind::thought-row kernel id)) :audience))))
                       ((string= what "events")
                        (let ((by (obj-get args "by")))
                          (if (and (stringp name) (plusp (length name)))
                              (%inspect-events kernel name (obj-get args "since")
                                               (and (stringp by) (plusp (length by)) (every (lambda (c) (or (alphanumericp c) (char= c #\_))) by) by))
                              "events needs name: an event type, such as voice.heard.judged.")))
                       ((null name) (format nil "~a needs a projection name; see the overview." what))
                       ((not (find-projection-p name)) (format nil "There is no projection ~a." name))
                       ((string= what "digest") (%inspect-digest kernel name))
                       ((string= what "rows")
                        (let ((rows (projection-rows kernel name
                                                     :table (obj-get args "table")
                                                     :column (obj-get args "column")
                                                     :value (obj-get args "value")
                                                     :limit (max 1 (min 50 (obj-get args "limit" 10))))))
                          (if rows
                              (format nil "~{~a~^~%~}" (mapcar #'json-encode rows))
                              "No rows match.")))
                       (t (format nil "I can inspect overview, failures, flags, rows, quarantine, live_changes or digest, not ~a." what))))
             (not-inspectable (e) (princ-to-string e))))))
