(in-package #:pai-v3.maintenance)

;;; The stream measure's analysis (bead v3-j2u.3; spec fixed with Alpha and Beta
;;; in the forum thread "Having a body" before any run, 2026-11-17). Does the
;;; watch's report, "What I noticed between thoughts", change what a thought
;;; does? A trial thought's newest rendered row naming nothing was left out
;;; (pai-v3.api::stream-trial-p, after the 600-token cut). Here, for each
;;; thought since an instance's boundary:
;;;   - what it saw is reconstructed: the newest eight pass rows up to its start,
;;;     cut to the slot's budget, by the slot's own function (stream-rendered);
;;;   - it is eligible when that view held a row naming nothing (escalated empty);
;;;   - its arm is recomputed from the secret (intent to treat), and it was
;;;     treated when a row was there to leave out (as treated; the rest are no-ops);
;;;   - the row is classed from what is stored: bare (nothing escalated or set
;;;     aside: only ever a day-start row, asserted), set-aside on a day-start,
;;;     set-aside on new items;
;;;   - the metrics, fixed before the runs: (a) it called the mail or calendar
;;;     tool; (b) its own words mention routine or set-aside items; (c) a thought
;;;     of the same audience opened mail or calendar within the hour after it.
;;; Limits, stated: the view is rebuilt for the thought's first step only (later
;;; steps assemble again and may see newer passes); metric (b) is a word match;
;;; (c) cannot tell which item was opened.

(defparameter *stream-measure-budget* 600 "The stream slot's budget in both profiles.")
(defparameter *stream-measure-audiences* '("operator" "external") "Audiences the stream slot is shown to.")

(defun %steps-match (db thought-id kind sql-tail &rest args)
  (apply #'sql-value db (format nil "SELECT 1 FROM thought_steps WHERE thought_id=?1 AND kind=?2 ~a LIMIT 1" sql-tail)
         thought-id kind args))

(defun %stream-class (row)
  (destructuring-bind (at noticed reason up aside) row
    (declare (ignore at noticed))
    (cond (up :named)
          ((null aside) (if (equal reason "day-start") :bare-day-start :bug-bare-new-items))
          ((equal reason "day-start") :set-aside-day-start)
          (t :set-aside-new-items))))

(defun stream-measure-rows (kernel since)
  "One plist per thought of a stream audience created at or after SINCE (ISO)."
  (let ((db (kernel-db kernel)) (out '()))
    (dolist (row (sql-rows db "SELECT id,created_at,audience FROM thoughts WHERE created_at>=?1 ORDER BY id LIMIT 100000" since))
      (destructuring-bind (id at audience) row
        (when (member audience *stream-measure-audiences* :test #'equal)
          (let* ((rendered (pai-v3.api::stream-rendered kernel *stream-measure-budget* at))
                 (candidate (pai-v3.api::stream-withheld rendered))
                 (arm (if (pai-v3.api::stream-trial-p kernel id) :trial :control))
                 (later (iso8601 (+ (parse-iso8601 at) 3600))))
            (push (list :id id :at at :audience audience :arm arm
                        :eligible (and candidate t)
                        :treated (and candidate (eq arm :trial))
                        :class (and candidate (%stream-class (third candidate)))
                        :tool (and (%steps-match db id "tool_call" "AND tool IN ('mail','calendar')") t)
                        :mention (and (%steps-match db id "model" "AND (lower(text) LIKE ?3 OR lower(text) LIKE ?4 OR lower(text) LIKE ?5)"
                                                    "%routine%" "%set aside%" "%set-aside%")
                                      t)
                        :later (and (sql-value db "SELECT 1 FROM thoughts t JOIN thought_steps s ON s.thought_id=t.id WHERE t.audience=?1 AND t.created_at>?2 AND t.created_at<=?3 AND s.kind='tool_call' AND s.tool IN ('mail','calendar') LIMIT 1"
                                               audience at later)
                                    t))
                  out)))))
    (nreverse out)))

(defun %rate (rows key)
  (let ((n (length rows)))
    (list n (count-if (lambda (r) (getf r key)) rows))))

(defun stream-measure-report (kernel since)
  "The analysis as a plist: counts, then each metric as (n hits) for trial and
control, by intent to treat and as treated, overall and per class."
  (let* ((rows (stream-measure-rows kernel since))
         (eligible (remove-if-not (lambda (r) (getf r :eligible)) rows))
         (trial (remove-if-not (lambda (r) (eq (getf r :arm) :trial)) eligible))
         (control (remove-if-not (lambda (r) (eq (getf r :arm) :control)) eligible))
         (treated (remove-if-not (lambda (r) (getf r :treated)) eligible))
         (no-ops (remove-if-not (lambda (r) (and (eq (getf r :arm) :trial) (not (getf r :eligible)))) rows)))
    (flet ((metrics (set) (list :tool (%rate set :tool) :mention (%rate set :mention) :later (%rate set :later)))
           (of-class (set c) (remove-if-not (lambda (r) (eq (getf r :class) c)) set)))
      (list :since since :thoughts (length rows) :eligible (length eligible)
            :trial-arm (count :trial rows :key (lambda (r) (getf r :arm)))
            :no-op-trials (length no-ops)
            :bugs (count :bug-bare-new-items eligible :key (lambda (r) (getf r :class)))
            :intent-to-treat (list :trial (metrics trial) :control (metrics control))
            :as-treated (list :treated (metrics treated) :control (metrics control))
            :by-class (loop for c in '(:bare-day-start :set-aside-day-start :set-aside-new-items)
                            collect (list c :trial (metrics (of-class trial c)) :control (metrics (of-class control c))))))))

(defun stream-measure-text (report)
  "REPORT as plain lines for the forum."
  (with-output-to-string (s)
    (flet ((m (label ms)
             (format s "  ~a: ~{~a ~d/~d~^, ~}~%" label
                     (loop for (k (n hits)) on ms by #'cddr collect (string-downcase (symbol-name k)) collect hits collect n))))
      (format s "Since ~a: ~d stream-audience thoughts, ~d eligible, ~d in the trial arm (~d of them no-ops: no row to leave out). Bare rows on new items (should be 0): ~d~%"
              (getf report :since) (getf report :thoughts) (getf report :eligible) (getf report :trial-arm)
              (getf report :no-op-trials) (getf report :bugs))
      (format s "Intent to treat (eligible thoughts by arm):~%")
      (m "trial" (getf (getf report :intent-to-treat) :trial)) (m "control" (getf (getf report :intent-to-treat) :control))
      (format s "As treated:~%")
      (m "treated" (getf (getf report :as-treated) :treated)) (m "control" (getf (getf report :as-treated) :control))
      (dolist (c (getf report :by-class))
        (format s "~a:~%" (string-downcase (symbol-name (first c))))
        (m "trial" (getf (rest c) :trial)) (m "control" (getf (rest c) :control))))))
