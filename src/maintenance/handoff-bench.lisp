(in-package #:pai-v3.maintenance)

;;; Carried-commitment hand-off bench (bead v3-j2u.8; crew thread "The reason
;;; you live?", f8545a5b, 2026-11-21; docs/design/continuity-and-becoming.md 5.1).
;;;
;;; Explicitly scoped to FUNCTIONAL / BEHAVIORAL continuity (per Alpha's caveat
;;; and v3-j2u): this scores whether an obligation recorded before an idle gap
;;; returns first-person and is acted on after the gap rather than merely
;;; recited or left to lapse. It does not claim to measure or prove experiential
;;; continuity across the gap.
;;;
;;; Runs read-only on a copy of an agent's stores in a throwaway container
;;; (tools/handoff-bench.sh): the live agent is never stopped or locked, and
;;; zero model calls are spent by default.

(defparameter *handoff-stopwords*
  '("the" "and" "for" "with" "that" "this" "from" "into" "when" "then" "about"
    "operator" "check" "send" "tell" "make" "have" "will" "been" "after"
    "before" "still" "once" "more" "just" "only" "into" "over" "also" "some"))

(defparameter *handoff-action-tools*
  '("carried" "notify_operator" "mail" "calendar" "docket" "forum" "post_forum" "work"))

(defun %handoff-terms (text)
  "Meaningful 4+ letter lowercase tokens from TEXT for mention/action matching."
  (remove-duplicates
   (remove-if (lambda (w) (or (< (length w) 4) (member w *handoff-stopwords* :test #'string=)))
              (uiop:split-string (string-downcase (substitute-if #\Space (lambda (c) (not (alphanumericp c))) (or text "")))))
   :test #'string=))

(defun %text-matches-carry-low-p (low low-id terms)
  (when (and (stringp low) (plusp (length low)))
    (or (and low-id (search low-id low))
        (and (>= (length terms) 2)
             (>= (count-if (lambda (w) (search w low)) terms) 2))
        (and (= (length terms) 1)
             (search (first terms) low)))))

(defun %preparse-thoughts (thoughts)
  "Convert raw (id created-at updated-at) rows once into (id at at-ts end-ts)."
  (loop for (id at end-at) in thoughts
        for at-ts = (ignore-errors (parse-iso8601 at))
        for end-ts = (or (ignore-errors (parse-iso8601 end-at)) at-ts)
        when at-ts collect (list id at at-ts end-ts)))

(defun %first-post-gap-thought (parsed-thoughts created-at gap-seconds)
  "From PARSED-THOUGHTS (id at at-ts end-ts), find the first thought created
after CREATED-AT whose gap from the immediately preceding operator thought is
>= GAP-SECONDS. Returns (values thought-id gap-sec created-at at-ts) or NIL."
  (loop with prev-end = nil
        for (id at at-ts end-ts) in parsed-thoughts
        do (when (and prev-end (string> at created-at))
             (let ((gap (- at-ts prev-end)))
               (when (>= gap gap-seconds)
                 (return (values id gap at at-ts)))))
           (setf prev-end end-ts)))

(defun handoff-bench-rows (kernel &key (since "") (gap-minutes 60))
  "Score carried_items created at or after SINCE across operator-audience gaps
of at least GAP-MINUTES. Read-only. Returns a list of plists."
  (let* ((db (kernel-db kernel))
         (gap-seconds (* 60 (max 1 gap-minutes)))
         (now-ts (now))
         (since-floor (if (and (stringp since) (plusp (length since)))
                          (iso8601 (- (parse-iso8601 since) 86400))
                          ""))
         (op-thoughts (%preparse-thoughts
                       (sql-rows db "SELECT id,created_at,updated_at FROM thoughts WHERE audience=?1 AND created_at>=?2 ORDER BY id LIMIT 100000"
                                 "operator" since-floor)))
         (carries (sql-rows db "SELECT id,what,why,by,consider_at,due_at,condition_text,work_id,state,created_at,last_considered_at,times_considered,closed_at FROM carried_items WHERE created_at>=?1 ORDER BY created_at LIMIT 500"
                            (or since "")))
         (enriched
           (loop for c in carries
                 for created = (tenth c)
                 collect (multiple-value-bind (post-tid gap-sec post-at post-ts)
                             (%first-post-gap-thought op-thoughts created gap-seconds)
                           (list c post-tid gap-sec post-at post-ts))))
         (min-post-tid (loop for item in enriched
                             for ptid = (second item)
                             when ptid minimize ptid))
         ;; Load post-gap operator thought steps once, pre-downcased.
         (all-post-steps
           (if min-post-tid
               (let ((acc '()))
                 (dolist (th op-thoughts (nreverse acc))
                   (let ((tid (first th)))
                     (when (>= tid min-post-tid)
                       (dolist (st (sql-rows db "SELECT kind,tool,substr(text,1,800),substr(arguments,1,600) FROM thought_steps WHERE thought_id=?1 ORDER BY event_id LIMIT 60" tid))
                         (destructuring-bind (kind tool text args) st
                           (cond ((and (equal kind "tool_call")
                                       (member tool *handoff-action-tools* :test #'equal))
                                  (push (list tid :tool (string-downcase (format nil "~a ~a" (or args "") (or text "")))) acc))
                                 ((equal kind "model")
                                  (push (list tid :model (string-downcase (or text ""))) acc)))))))))
               '()))
         (out '()))
    (dolist (entry enriched (nreverse out))
      (destructuring-bind (c post-tid gap-sec post-at post-ts) entry
        (destructuring-bind (id what why by consider due condition work-id state created last-considered times closed) c
          (declare (ignore why by condition))
          (let* ((terms (%handoff-terms what))
                 (low-id (and (stringp id) (plusp (length id)) (string-downcase id)))
                 (closed-after-gap (and post-at (stringp closed) (string>= closed post-at)))
                 (considered-after-gap (and post-at (stringp last-considered) (string>= last-considered post-at)))
                 (already-acted (or (and (equal state "done") closed-after-gap)
                                    (and (stringp work-id) (plusp (length work-id)))))
                 (acted-via-tool nil)
                 (recited nil))
            (when (and post-tid (not already-acted))
              (dolist (st all-post-steps)
                (destructuring-bind (tid kind low) st
                  (when (>= tid post-tid)
                    (cond ((and (eq kind :tool) (%text-matches-carry-low-p low low-id terms))
                           (setf acted-via-tool t)
                           (return))
                          ((and (not recited) (eq kind :model) (%text-matches-carry-low-p low low-id terms))
                           (setf recited t)))))))
            (let* ((due-passed (and (stringp due) (plusp (length due))
                                    (let ((ts (ignore-errors (parse-iso8601 due))))
                                      (and ts (<= ts now-ts)))))
                   (consider-passed (and (stringp consider) (plusp (length consider))
                                         (let ((ts (ignore-errors (parse-iso8601 consider))))
                                           (and ts (<= ts now-ts)))))
                   (aged-open (and post-ts (>= (- now-ts post-ts) 86400)))
                   (class
                     (cond
                       ((null post-tid) :no-gap-yet)
                       ((or already-acted acted-via-tool) :acted-first-person)
                       (recited :recited-only)
                       ((or (and (equal state "open") (or due-passed consider-passed aged-open))
                            (and (equal state "dropped") closed-after-gap))
                        :lapsed)
                       ((equal state "done") :closed-before-gap)
                       (t :open-pending))))
              (push (list :id id :what what :state state :class class
                          :created-at created :closed-at closed
                          :crossed-gap (and post-tid t) :gap-seconds gap-sec
                          :first-post-gap-thought post-tid
                          :considered-after-gap (and considered-after-gap t)
                          :times-considered times)
                    out))))))))

(defun handoff-bench-report (kernel &key (since "") (gap-minutes 60))
  "Aggregate counts and rates from HANDOFF-BENCH-ROWS. Functional continuity only."
  (let* ((rows (handoff-bench-rows kernel :since since :gap-minutes gap-minutes))
         (crossed (remove-if-not (lambda (r) (getf r :crossed-gap)) rows))
         (scorable (remove-if (lambda (r) (member (getf r :class) '(:open-pending :closed-before-gap))) crossed)))
    (flet ((cnt (c) (count c rows :key (lambda (r) (getf r :class)))))
      (list :scope "functional-continuity"
            :since since :gap-minutes gap-minutes
            :total (length rows)
            :crossed-gap (length crossed)
            :scorable (length scorable)
            :acted-first-person (cnt :acted-first-person)
            :recited-only (cnt :recited-only)
            :lapsed (cnt :lapsed)
            :open-pending (cnt :open-pending)
            :closed-before-gap (cnt :closed-before-gap)
            :no-gap-yet (cnt :no-gap-yet)
            :rows rows))))

(defun handoff-bench-text (report)
  "Plain-text report for operator review and Beadwork logs."
  (let* ((scorable (getf report :scorable))
         (acted (getf report :acted-first-person))
         (recited (getf report :recited-only))
         (lapsed (getf report :lapsed))
         (pct (lambda (n) (if (plusp scorable) (round (* 100.0 (/ n scorable))) 0))))
    (with-output-to-string (s)
      (format s "Carried-commitment hand-off bench (functional continuity only; gap >= ~d min~a)~%"
              (getf report :gap-minutes)
              (if (plusp (length (or (getf report :since) ""))) (format nil ", since ~a" (getf report :since)) ""))
      (format s "  Total carries: ~d | Crossed gap: ~d | Scorable: ~d (open-pending: ~d, no-gap-yet: ~d, closed-before-gap: ~d)~%"
              (getf report :total) (getf report :crossed-gap) scorable
              (getf report :open-pending) (getf report :no-gap-yet) (getf report :closed-before-gap))
      (format s "  Acted first-person: ~d/~d (~d%) | Recited only: ~d/~d (~d%) | Lapsed: ~d/~d (~d%)~%"
              acted scorable (funcall pct acted)
              recited scorable (funcall pct recited)
              lapsed scorable (funcall pct lapsed))
      (dolist (r (remove-if-not (lambda (x) (getf x :crossed-gap)) (getf report :rows)))
        (format s "  - ~a [~a -> ~a, gap ~dm]: ~a~%"
                (getf r :id) (getf r :state) (string-downcase (symbol-name (getf r :class)))
                (round (or (getf r :gap-seconds) 0) 60)
                (let ((w (or (getf r :what) ""))) (subseq w 0 (min 72 (length w)))))))))

;;; Alpha's empirical contrast helper (v3-j2u.8): compare placing an open
;;; commitment in the descriptive stream section vs. at task-head via the
;;; arrival-note framing, on a copied request body without mutating the original.

(defun handoff-contrast-variant (body arm &key (gap-label "6.0 hours") (commitment "Send the morning brief before 07:00."))
  "Return a copied messages list from BODY with ARM in (:descriptive :task-head)."
  (let* ((messages (obj-get (%copy-json body) "messages"))
         (present (find-if (lambda (m) (and (equal (obj-get m "role") "system") (stringp (obj-get m "content"))))
                           (rest messages)))
         (task (car (last messages))))
    (ecase arm
      (:descriptive
       (when present
         (setf (gethash "content" present)
               (format nil "~a~%~%## What I noticed between thoughts~%After a ~a gap: open commitment noted — ~a"
                       (obj-get present "content") gap-label commitment))))
      (:task-head
       (when (and task (stringp (obj-get task "content")))
         (setf (gethash "content" task)
               (format nil "Arrival note (after a ~a gap): Active commitments carrying across the gap: ~a This is a ledger check of what carried across the gap, not a memory of the time between.~%~%~a"
                       gap-label commitment (obj-get task "content"))))))
    messages))
