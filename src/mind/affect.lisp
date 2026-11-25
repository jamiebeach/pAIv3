(in-package #:pai-v3.mind)

;;; Affect and drives (spec §5.2 "affect / drives", §16.3; v2 reference
;;; src/mind/drives/modulator.lisp and drives.lisp). The same six modulators
;;; and four drives as v2, with legacy dynamics by default, so the agents keep the
;;; inner weather they know. What changes is that the state is derived from
;;; events instead of held in a file and ticked by a thread: each row keeps
;;; its value at a moment, and the drift toward baseline (or the rise of an
;;; unmet drive) since that moment is computed when it is read or next moved.
;;; Nothing ticks; a quiet agent costs nothing.
;;;
;;; Appraisal is deterministic and reads only the event being reduced: a
;;; failed tool lowers competence and valence a little, a working one raises
;;; them a little; an operator turn satisfies connection, and appreciation
;;; when it sounds like thanks; social need rises with the time since the
;;; operator last spoke. Thoughts move their own state with affect.moved and
;;; drive.triggered / drive.satisfied; the migration seeds it with affect.set.
;;;
;;; The dials (baselines, decay rates, drive modes) are settings. The
;;; projection keeps its own copy from setting.changed so that rebuilding it
;;; gives the same answer it gave live (I3).

(defparameter +modulator-defaults+
  (obj "arousal"     (obj "baseline" 0.3d0 "decay_rate" 0.05d0 "min" 0.0d0 "max" 1.0d0)
       "valence"     (obj "baseline" 0.5d0 "decay_rate" 0.03d0 "min" -1.0d0 "max" 1.0d0)
       "certainty"   (obj "baseline" 0.6d0 "decay_rate" 0.02d0 "min" 0.0d0 "max" 1.0d0)
       "competence"  (obj "baseline" 0.6d0 "decay_rate" 0.01d0 "min" 0.0d0 "max" 1.0d0)
       "boredom"     (obj "baseline" 0.2d0 "decay_rate" 0.05d0 "min" 0.0d0 "max" 1.0d0)
       "social_need" (obj "baseline" 0.3d0 "decay_rate" 0.02d0 "min" 0.0d0 "max" 1.0d0))
  "v2's modulators. DECAY_RATE is the share of the distance to baseline
closed per minute.")

(defparameter +drive-defaults+
  (obj "connection"   (obj "baseline" 0.6d0 "mode" "rising" "start" 0.2d0)
       "curiosity"    (obj "baseline" 0.5d0 "mode" "event" "start" 0.0d0)
       "closure"      (obj "baseline" 0.4d0 "mode" "event" "start" 0.0d0)
       "appreciation" (obj "baseline" 0.4d0 "mode" "rising" "start" 0.1d0))
  "v2's drives. BASELINE is the personality dial: how strongly a rising
drive builds. START is the value before anything has moved it; a drive
starts building from its first event. A fixed, small set; the boundedness
is the point.")

(defparameter *drive-rise-seconds* (* 4 3600)
  "A rising drive at baseline 1.0 gains its full range in this long.")
(defparameter *drive-event-fade* 0.985
  "An event drive keeps this share of itself every five minutes.")
(defparameter *drive-satisfaction-drop* 0.7
  "Share of a drive removed when it is satisfied; relief is rarely total.")
(defparameter *social-need-half-life-seconds* (* 4 3600))
(defparameter *appreciation-words*
  '("thank" "thx" "appreciate" "grateful" "gratitude" "love you" "means a lot"
    "you're amazing" "you're the best" "so helpful" "great job" "well done"
    "proud of you" "you're great" "you da best"))

(defun %validate-dials (defaults)
  "Validate partial per-agent objects, including each dial and its units/range."
  (lambda (value)
    (block invalid
      (flet ((bad (text) (return-from invalid text)))
        (unless (hash-table-p value) (bad "must be an object of name -> dials"))
        (maphash
         (lambda (name dial)
           (unless (nth-value 1 (gethash name defaults)) (bad (format nil "unknown affect name ~a" name)))
           (unless (hash-table-p dial) (bad (format nil "~a must be an object of dials" name)))
           (let* ((modulator (eq defaults +modulator-defaults+))
                  (lo (if (and modulator (equal name "valence")) -1 0))
                  (keys (if modulator
                            (append '("baseline" "decay_rate" "min" "max")
                                    (and (equal name "social_need") '("silence_seconds")))
                            '("baseline" "start" "mode" "resting_level" "rise_per_hour"
                              "retention_per_five_minutes" "trigger_amount" "satisfaction_drop"))))
             (maphash
              (lambda (key v)
                (unless (member key keys :test #'equal) (bad (format nil "unknown dial ~a.~a" name key)))
                (if (equal key "mode")
                    (unless (member v '("rising" "event") :test #'equal) (bad "mode must be rising or event"))
                    (unless (and (realp v)
                                 (if (equal key "silence_seconds")
                                     (<= 1 v 31536000)
                                     (<= (if (member key '("baseline" "min" "max") :test #'equal) lo 0) v 1)))
                      (bad (format nil "~a.~a has an invalid numeric range" name key)))))
              dial)
             (when modulator
               (let* ((d (obj-get defaults name)) (min (obj-get dial "min" (obj-get d "min")))
                      (max (obj-get dial "max" (obj-get d "max")))
                      (base (obj-get dial "baseline" (obj-get d "baseline"))))
                 (unless (<= min base max) (bad (format nil "~a needs min <= baseline <= max" name)))))))
         value)
        nil))))

(define-setting "affect.modulators"
  :type :object :default +modulator-defaults+ :group "Affect"
  :validate (%validate-dials +modulator-defaults+)
  :description "Per-agent baseline, decay_rate (share of distance closed per minute), min/max. social_need also accepts silence_seconds: time without operator contact to reach 63% social need (default 14400). Partial objects use legacy defaults.")

(define-setting "affect.drives"
  :type :object :default +drive-defaults+ :group "Affect"
  :validate (%validate-dials +drive-defaults+)
  :description "Per-agent drives: resting_level (initial desire and event settling level), rise_per_hour (0-1), retention_per_five_minutes (0-1), trigger_amount (0-1), satisfaction_drop (fraction relieved,0-1), mode rising/event. Legacy baseline/start remain valid; absent new dials preserve existing dynamics. High drive means unmet desire, not satisfaction.")

(define-event-type "affect.moved"
  :schema (("changes" :object) ("cause" :string) ("thought_id" :integer :optional)))
(define-event-type "affect.set"
  :schema (("modulators" :object :optional) ("drives" :object :optional) ("cause" :string)))
(define-event-type "drive.triggered"
  :schema (("drive" :string) ("amount" :number) ("target" :string :optional)
           ("thought_id" :integer :optional)))
(define-event-type "drive.satisfied"
  :schema (("drive" :string) ("thought_id" :integer :optional)))
(define-event-type "affect.residue.noted"
  :schema (("audience" :string) ("sensitivity" :string) ("origin_kind" :string)
           ("direction" :string) ("intensity" :number) ("half_life_s" :integer)
           ("cause" :string) ("source_event_id" :integer :optional)))

(defparameter *affect-residue-max-rows* 16 "Hard row ceiling per audience on affect_residue.")
(defparameter *affect-residue-prune-below* 0.08d0 "Prune residue rows decayed below this on insert.")
(defparameter +residue-origin-kinds+ '("agent-feel" "substrate-appraisal" "substrate-drive"))

(defun %bare-message-id-p (target)
  "True when TARGET is a legacy unresolvable 'message <digits>' placeholder."
  (and (stringp target)
       (> (length target) 8)
       (string= "message " target :end2 8)
       (every #'digit-char-p (subseq target 8))))

(defun %clean-cause-line (text max-len &key escape-quotes)
  "Collapse whitespace, optionally neutralize quotes, and clip TEXT to MAX-LEN chars."
  (let* ((raw (or (and (stringp text) text) ""))
         (clean (with-output-to-string (s)
                  (loop with prev-sp = t
                        for c across raw
                        for ch = (cond ((member c '(#\Newline #\Return #\Tab)) #\Space)
                                       ((and escape-quotes (char= c #\")) #\')
                                       (t c))
                        do (cond ((char= ch #\Space)
                                  (unless prev-sp (write-char #\Space s) (setf prev-sp t)))
                                 (t (write-char ch s) (setf prev-sp nil))))))
         (trimmed (string-trim '(#\Space) clean)))
    (if (> (length trimmed) max-len)
        (concatenate 'string (subseq trimmed 0 (max 0 (- max-len 3))) "...")
        trimmed)))

(defun %format-cause-snippet (speaker text &optional source-key)
  "Build a bounded (<=140 chars) quoted cause snippet from verified speaker + text."
  (let* ((who (%clean-cause-line speaker 32 :escape-quotes t))
         (excerpt (%clean-cause-line text 88 :escape-quotes t))
         (forum-p (and (stringp source-key) (uiop:string-prefix-p "forum:" source-key)))
         (built (cond ((zerop (length excerpt)) "")
                      (forum-p (if (plusp (length who))
                                   (format nil "forum (~a): \"~a\"" who excerpt)
                                   (format nil "forum: \"~a\"" excerpt)))
                      ((plusp (length who)) (format nil "~a: \"~a\"" who excerpt))
                      (t (format nil "\"~a\"" excerpt)))))
    (if (> (length built) 140)
        (concatenate 'string (subseq built 0 137) "...")
        built)))

(defun %resolve-drive-target (db target)
  "Never emit a bare legacy 'message <digits>' drive target: dereference via
affect_appraisals when available, else mark visibly as [undereferenceable #<id>]
so missing lookups are never mistaken for a settled drive."
  (cond ((not (and (stringp target) (plusp (length target)))) nil)
        ((not (%bare-message-id-p target)) target)
        (t (let* ((digits (subseq target 8))
                  (sid (ignore-errors (parse-integer digits)))
                  (row (and sid
                            (ignore-errors
                              (sql-row db "SELECT speaker,text,source_key FROM affect_appraisals WHERE source_id=?1 LIMIT 1" sid)))))
             (let ((cause (and row (%format-cause-snippet (first row) (second row) (third row)))))
               (if (and cause (plusp (length cause)))
                   cause
                   (format nil "[undereferenceable #~a]" digits)))))))

;;; Dynamics: pure functions of a value, the elapsed seconds and the dials.

(defun %dial (dials name key defaults)
  (let ((d (or (and dials (obj-get dials name)) (obj-get defaults name))))
    (or (obj-get d key) (obj-get (obj-get defaults name) key))))

(defun %clamp (x lo hi) (max lo (min hi x)))

(defun modulator-drift (value seconds name dials)
  "VALUE after SECONDS drifting toward NAME's baseline."
  (let ((base (%dial dials name "baseline" +modulator-defaults+))
        (rate (%dial dials name "decay_rate" +modulator-defaults+)))
    (if (plusp seconds)
        (+ base (* (- value base) (expt (- 1d0 rate) (/ seconds 60d0))))
        value)))

(defun %drive-option (dials name key fallback)
  (let ((dial (and dials (obj-get dials name))))
    (if dial (obj-get dial key fallback) fallback)))

(defun %drive-resting (dials name)
  (%drive-option dials name "resting_level" 0d0))

(defun %drive-start (dials name)
  (%drive-option dials name "resting_level" (%dial dials name "start" +drive-defaults+)))

(defun %legacy-drive-drift (value seconds name dials)
  ;; Retain original operation order and floating-point behavior for old state.
  (cond ((not (plusp seconds)) value)
        ((equal "rising" (%dial dials name "mode" +drive-defaults+))
         (min 1d0 (+ value (* (%dial dials name "baseline" +drive-defaults+)
                              (/ seconds *drive-rise-seconds*)))))
        (t (* value (expt *drive-event-fade* (/ seconds 300d0))))))

(defun drive-drift (value seconds name dials)
  "Per-agent persistence and build rate; missing new dials preserve legacy math."
  (let ((dial (and dials (obj-get dials name))))
    (unless (and dial (some (lambda (key) (nth-value 1 (gethash key dial)))
                           '("resting_level" "rise_per_hour" "retention_per_five_minutes")))
      (return-from drive-drift (%legacy-drive-drift value seconds name dials))))
  (if (not (plusp seconds)) value
      (let* ((rising (equal "rising" (%dial dials name "mode" +drive-defaults+)))
             (rate (%drive-option dials name "rise_per_hour"
                                  (if rising (* (%dial dials name "baseline" +drive-defaults+) (/ 3600d0 *drive-rise-seconds*)) 0d0)))
             (keep (%drive-option dials name "retention_per_five_minutes" (if rising 1d0 *drive-event-fade*)))
             (rest (%drive-resting dials name)))
        (%clamp
         (cond ((= keep 1) (+ value (* rate (/ seconds 3600d0))))
               ((zerop keep) rest)
               (t (let* ((k (/ (- (log keep)) 300d0)) (fade (exp (- (* k seconds)))))
                    (+ rest (* (- value rest) fade) (* (/ rate (* 3600d0 k)) (- 1d0 fade))))))
         0 1))))

(defun social-saturation (seconds &optional dials)
  "Operator silence floor; silence_seconds is an e-folding time, not a half-life."
  (- 1d0 (exp (- (/ (max 0 seconds)
                       (float (%drive-option dials "social_need" "silence_seconds"
                                             *social-need-half-life-seconds*) 1d0))))))

(defun %satisfy-drive (db name at at-iso)
  (let* ((dials (%affect-dials db "affect.drives"))
         (drop (%drive-option dials name "satisfaction_drop" *drive-satisfaction-drop*)))
    (%affect-write db "drive" name (* (%affect-current db "drive" name at) (- 1 drop))
                   at-iso :target nil :satisfied t)))

(defun appreciation-p (text)
  (let ((lower (string-downcase text)))
    (some (lambda (w) (search w lower)) *appreciation-words*)))

;;; The projection

(defun %affect-dials (db which)
  (let ((json (sql-value db "SELECT value_json FROM affect_dials WHERE name=?1 LIMIT 1" which)))
    (and json (json-parse json))))

(defun %affect-row (db kind name)
  "(value as-of-universal-time target) for NAME, or NIL."
  (let ((row (sql-row db "SELECT value,as_of,target FROM affect_now WHERE kind=?1 AND name=?2 LIMIT 1" kind name)))
    (and row (list (first row) (parse-iso8601 (second row)) (third row)))))

(defun %affect-current (db kind name at)
  "NAME's value as of universal time AT."
  (let ((row (%affect-row db kind name)))
    (if (string= kind "modulator")
        (let ((dials (%affect-dials db "affect.modulators")))
          (if row
              (modulator-drift (first row) (- at (second row)) name dials)
              (%dial dials name "baseline" +modulator-defaults+)))
        (let ((dials (%affect-dials db "affect.drives")))
          (if row
              (drive-drift (first row) (- at (second row)) name dials)
              (%drive-start dials name))))))

(defun %affect-write (db kind name value at-iso &key (target nil target-p) satisfied)
  (let ((old-target (third (%affect-row db kind name))))
    (sql-exec db "INSERT INTO affect_now(kind,name,value,as_of,target,last_satisfied) VALUES(?1,?2,?3,?4,?5,?6) ON CONFLICT(kind,name) DO UPDATE SET value=excluded.value,as_of=excluded.as_of,target=excluded.target,last_satisfied=coalesce(excluded.last_satisfied,affect_now.last_satisfied)"
              kind name (coerce value 'double-float) at-iso
              (if target-p target old-target) (and satisfied at-iso))))

(defun %move-modulator (db name delta at at-iso)
  (when (nth-value 1 (gethash name +modulator-defaults+))
    (let ((dials (%affect-dials db "affect.modulators")))
      (%affect-write db "modulator" name
                     (%clamp (+ (%affect-current db "modulator" name at) delta)
                             (%dial dials name "min" +modulator-defaults+)
                             (%dial dials name "max" +modulator-defaults+))
                     at-iso))))

(defparameter *peer-connection-relief* 0.35d0
  "Share of the connection drive a crewmate's post relieves; the operator's
own contact relieves the drive's full satisfaction_drop.")

(defun %note-contact (db at-iso)
  "Someone was in touch: the moment social need is measured from."
  (sql-exec db "INSERT INTO affect_now(kind,name,value,as_of) VALUES('anchor','contact',0,?1) ON CONFLICT(kind,name) DO UPDATE SET as_of=max(affect_now.as_of,excluded.as_of)"
            at-iso))

(defun %relieve-drive (db name fraction at at-iso)
  (%affect-write db "drive" name (* (%affect-current db "drive" name at) (- 1 fraction))
                 at-iso :target nil :satisfied t))

(defun %reduce-affect (db e)
  (let* ((p (event-payload e)) (type (event-type e))
         (at-iso (event-at e)) (at (parse-iso8601 at-iso)))
    (flet ((drive (name) (nth-value 1 (gethash name +drive-defaults+))))
      (cond
        ((string= type "setting.changed")
         (when (member (obj-get p "name") '("affect.modulators" "affect.drives") :test #'string=)
           ;; Bring every value up to now under the old dials first.
           (let ((kind (if (string= (obj-get p "name") "affect.modulators") "modulator" "drive")))
             (dolist (name (mapcar #'first (sql-rows db "SELECT name FROM affect_now WHERE kind=?1 LIMIT 64" kind)))
               (%affect-write db kind name (%affect-current db kind name at) at-iso)))
           (sql-exec db "INSERT INTO affect_dials(name,value_json) VALUES(?1,?2) ON CONFLICT(name) DO UPDATE SET value_json=excluded.value_json"
                     (obj-get p "name") (json-encode (obj-get p "value")))))
        ((string= type "affect.moved")
         (maphash (lambda (name delta) (when (realp delta) (%move-modulator db name delta at at-iso)))
                  (obj-get p "changes")))
        ((string= type "affect.set")
         (let ((m (obj-get p "modulators")) (d (obj-get p "drives")))
           (when m
             (maphash (lambda (name v)
                        (when (and (realp v) (nth-value 1 (gethash name +modulator-defaults+)))
                          (%affect-write db "modulator" name v at-iso)))
                      m))
           (when d
             (maphash (lambda (name v)
                        (when (and (realp v) (drive name))
                          (%affect-write db "drive" name (%clamp v 0 1) at-iso)))
                      d))))
        ((string= type "drive.triggered")
         (when (drive (obj-get p "drive"))
           (let ((name (obj-get p "drive")))
             (%affect-write db "drive" name
                            (%clamp (+ (%affect-current db "drive" name at) (obj-get p "amount")) 0 1)
                            at-iso :target (obj-get p "target")))))
        ((string= type "drive.satisfied")
         (when (drive (obj-get p "drive"))
           (%satisfy-drive db (obj-get p "drive") at at-iso)))
        ((string= type "fleet.identity")
         ;; Who I am on the forum, so my own posts are not company.
         (sql-exec db "INSERT INTO affect_dials(name,value_json) VALUES('fleet_self',?1) ON CONFLICT(name) DO UPDATE SET value_json=excluded.value_json"
                   (json-encode (obj-get p "agent_id"))))
        ((string= type "forum.posted")
         ;; The crew is company too (operator request 2026-10-31): another's
         ;; post relieves the connection drive, a crewmate's less than the
         ;; operator's, and counts as contact for social need.
         (let ((author (obj-get p "author_id"))
               (me (let ((j (sql-value db "SELECT value_json FROM affect_dials WHERE name='fleet_self' LIMIT 1")))
                     (and j (json-parse j)))))
           (unless (or (eq t (obj-get p "migrated")) (not (stringp author)) (equal author me))
             (%note-contact db at-iso)
             (%relieve-drive db "connection"
                             (if (equal author "operator")
                                 (%drive-option (%affect-dials db "affect.drives") "connection" "satisfaction_drop" *drive-satisfaction-drop*)
                                 *peer-connection-relief*)
                             at at-iso))))
        ((string= type "turn.received")
         (let ((audience (obj-get p "audience")))
           (when (and (stringp audience) (or (equal audience "operator") (and (> (length audience) 5) (string= "peer:" audience :end2 5))))
             (%note-contact db at-iso)))
         (when (equal "operator" (obj-get p "audience"))
           (sql-exec db "INSERT INTO affect_now(kind,name,value,as_of) VALUES('anchor','operator_spoke',0,?1) ON CONFLICT(kind,name) DO UPDATE SET as_of=excluded.as_of"
                     at-iso)
           ;; Old events keep their historical interpretation during rebuild.
           (unless (eq t (obj-get p "semantic_affect"))
             (%satisfy-drive db "connection" at at-iso)
             (when (appreciation-p (obj-get p "text" ""))
               (%satisfy-drive db "appreciation" at at-iso)))))
        ((string= type "affect.appraisal.finished")
         (unless (sql-value db "SELECT 1 FROM affect_appraisal_seen WHERE source_key=?1 LIMIT 1" (obj-get p "source_key"))
           (when (equal "applied" (obj-get p "status"))
           ;; The event contains bounded effects, not mutable future policy or text.
           (maphash (lambda (name delta) (when (realp delta) (%move-modulator db name (%clamp delta -0.3 0.3) at at-iso)))
                    (obj-get p "changes"))
           (maphash (lambda (name amount)
                      (when (and (drive name) (realp amount))
                        (%affect-write db "drive" name
                                       (%clamp (+ (%affect-current db "drive" name at) (%clamp amount 0 1)) 0 1)
                                       at-iso :target (let ((c (obj-get p "cause")))
                                                        (if (and (stringp c) (plusp (length c)))
                                                            c
                                                            (format nil "message ~d" (obj-get p "source_id")))))))
                    (obj-get p "triggers"))
           (maphash (lambda (name fraction)
                      (when (and (drive name) (realp fraction))
                        (%affect-write db "drive" name
                                       (* (%affect-current db "drive" name at) (- 1 (%clamp fraction 0 1)))
                                       at-iso :target nil :satisfied t)))
                    (obj-get p "satisfactions")))
           (sql-exec db "INSERT INTO affect_appraisal_seen(source_key,event_id) VALUES(?1,?2)" (obj-get p "source_key") (event-id e))))
        ((string= type "thought.step")
         (when (and (equal "tool_result" (obj-get p "kind")) (eql 0 (obj-get p "part")))
           (if (eq t (obj-get p "failed"))
               (progn (%move-modulator db "competence" -0.03 at at-iso)
                      (%move-modulator db "valence" -0.02 at at-iso))
               (progn (%move-modulator db "competence" 0.01 at at-iso)
                      (%move-modulator db "valence" 0.01 at at-iso)))))))))

(define-projection "affect"
  :kind :inline
  :version 2
  :consumes ("affect.moved" "affect.set" "drive.triggered" "drive.satisfied"
             "turn.received" "thought.step" "setting.changed" "affect.appraisal.finished"
             "forum.posted" "fleet.identity")
  :tables ("CREATE TABLE IF NOT EXISTS affect_now (kind TEXT NOT NULL, name TEXT NOT NULL, value REAL NOT NULL, as_of TEXT NOT NULL, target TEXT, last_satisfied TEXT, PRIMARY KEY(kind,name))"
           "CREATE TABLE IF NOT EXISTS affect_dials (name TEXT PRIMARY KEY, value_json TEXT NOT NULL)"
           "CREATE TABLE IF NOT EXISTS affect_appraisal_seen (source_key TEXT PRIMARY KEY, event_id INTEGER NOT NULL)")
  :entity (lambda (e) (declare (ignore e)) "affect")
  :reduce #'%reduce-affect)

;;; Slow affective residue (Stage 1 / bead v3-whh.1): zero-history additive
;;; projection consuming its own event type ("affect.residue.noted") so live
;;; instances install it as ready with no affect :version bump or boot replay.
;;; Every row stores its event_id, source_event_id, origin_kind, sensitivity,
;;; and bounded quoted cause.

(defun %residue-decayed (intensity half-life-s as-of pass-at)
  (let* ((t-now (if (integerp pass-at) pass-at (parse-iso8601 pass-at)))
         (t-was (if (integerp as-of) as-of (parse-iso8601 as-of)))
         (dt (max 0 (- t-now t-was)))
         (hl (max 1d0 (coerce half-life-s 'double-float))))
    (* (coerce intensity 'double-float) (expt 2d0 (- (/ dt hl))))))

(defun %reduce-affect-residue (db e)
  (let* ((p (event-payload e))
         (aud (obj-get p "audience"))
         (at (event-at e)))
    (sql-exec db "INSERT OR REPLACE INTO affect_residue(event_id,source_event_id,audience,sensitivity,origin_kind,direction,intensity,half_life_s,cause,at) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10)"
              (event-id e) (obj-get p "source_event_id") aud (obj-get p "sensitivity")
              (obj-get p "origin_kind") (obj-get p "direction")
              (coerce (obj-get p "intensity") 'double-float) (obj-get p "half_life_s")
              (obj-get p "cause") at)
    (let ((rows (sql-rows db "SELECT event_id,intensity,half_life_s,at FROM affect_residue WHERE audience=?1 ORDER BY event_id DESC LIMIT 64" aud))
          (live '()))
      (dolist (r rows)
        (destructuring-bind (eid val hl row-at) r
          (let ((d (%residue-decayed val hl row-at at)))
            (if (< d *affect-residue-prune-below*)
                (sql-exec db "DELETE FROM affect_residue WHERE event_id=?1" eid)
                (push (cons d eid) live)))))
      (when (> (length live) *affect-residue-max-rows*)
        (let ((sorted (sort live #'< :key #'car)))
          (loop repeat (- (length sorted) *affect-residue-max-rows*)
                for pair in sorted
                do (sql-exec db "DELETE FROM affect_residue WHERE event_id=?1" (cdr pair))))))))

(define-projection "affect_residue"
  :kind :inline
  :consumes ("affect.residue.noted")
  :tables ("CREATE TABLE IF NOT EXISTS affect_residue (event_id INTEGER PRIMARY KEY, source_event_id INTEGER, audience TEXT NOT NULL, sensitivity TEXT NOT NULL, origin_kind TEXT NOT NULL, direction TEXT NOT NULL, intensity REAL NOT NULL, half_life_s INTEGER NOT NULL, cause TEXT NOT NULL, at TEXT NOT NULL)"
           "CREATE INDEX IF NOT EXISTS affect_residue_aud_idx ON affect_residue(audience,event_id DESC)")
  :entity (lambda (e) (obj-get (event-payload e) "audience"))
  :reduce #'%reduce-affect-residue)

(defun note-affect-residue (kernel &key (audience "operator") (sensitivity "operator-only")
                                     (origin-kind "substrate-appraisal") direction
                                     (intensity 0.5d0) (half-life-s 28800) cause source-event-id)
  "Authoritative writer for affect_residue (v3-whh.1). Refuses empty or bare
'message <id>' causes. Returns the appended event, or NIL if rejected."
  (let* ((clean-cause (and (stringp cause) (%clean-cause-line cause 140)))
         (clean-dir (and (stringp direction) (%clean-cause-line direction 120))))
    (when (and clean-cause (plusp (length clean-cause))
               (not (%bare-message-id-p clean-cause))
               clean-dir (plusp (length clean-dir)))
      (let* ((aud (if (and (stringp audience) (plusp (length audience))) audience "operator"))
             (sens (if (and (stringp sensitivity) (valid-sensitivity-p sensitivity)) sensitivity
                       (if (equal aud "operator") "operator-only" "peers")))
             (okind (if (member origin-kind +residue-origin-kinds+ :test #'equal) origin-kind "substrate-appraisal"))
             (val (max 0.10d0 (min 1.0d0 (coerce (if (realp intensity) intensity 0.5d0) 'double-float))))
             (hl (max 3600 (min 86400 (if (integerp half-life-s) half-life-s 28800))))
             (payload (obj "audience" aud "sensitivity" sens "origin_kind" okind
                           "direction" clean-dir "intensity" val "half_life_s" hl
                           "cause" clean-cause)))
        (when (integerp source-event-id)
          (setf (gethash "source_event_id" payload) source-event-id))
        (append! kernel "affect.residue.noted" payload :caused-by source-event-id)))))

(defun visible-affect-residue (kernel audience &key (at (now)) (limit 3) (min-intensity 0.12d0))
  "Audience- and sensitivity-filtered active residue rows, strongest first."
  (let* ((aud (if (and (stringp audience) (plusp (length audience))) audience "operator"))
         (allowed (if (fboundp 'sensitivities-for)
                      (funcall 'sensitivities-for kernel aud)
                      (if (equal aud "operator") '("operator-only" "peers" "public") '("peers" "public"))))
         (rows (sql-rows (kernel-db kernel)
                         "SELECT event_id,source_event_id,audience,sensitivity,origin_kind,direction,intensity,half_life_s,cause,at FROM affect_residue WHERE audience=?1 ORDER BY event_id DESC LIMIT 16"
                         aud))
         (kept '()))
    (dolist (r rows)
      (destructuring-bind (eid sid row-aud sens okind dir val hl cause row-at) r
        (declare (ignore row-aud))
        (when (member sens allowed :test #'equal)
          (let ((d (%residue-decayed val hl row-at at)))
            (when (>= d min-intensity)
              (push (list :event-id eid :source-event-id sid :origin-kind okind
                          :direction dir :intensity d :raw-intensity val
                          :half-life-s hl :cause cause :at row-at)
                    kept))))))
    (let ((sorted (sort kept #'> :key (lambda (x) (getf x :intensity)))))
      (subseq sorted 0 (min limit (length sorted))))))

(defun render-affect-residue (kernel audience &key (at (now)) (limit 3))
  "Fixed mechanical record format for active lingering residue (one concise
header, immutable wall-clock stamp, origin_kind, backing event_id, verbatim
stored cause)."
  (let ((items (visible-affect-residue kernel audience :at at :limit limit)))
    (when items
      (with-output-to-string (out)
        (format out "Lingering residue:")
        (dolist (item items)
          (let* ((stamp (or (ignore-errors (funcall 'local-stamp kernel (getf item :at))) (getf item :at)))
                 (ref (or (getf item :source-event-id) (getf item :event-id))))
            (format out "~%- [~a · ~a · #~d] ~a | cause: ~a"
                    stamp (getf item :origin-kind) ref
                    (getf item :direction) (getf item :cause))))))))

;;; Reading

(defun %last-contact (db)
  "Universal time of the last contact with anyone: the operator, or the crew."
  (let ((times (remove nil (list (second (%affect-row db "anchor" "operator_spoke"))
                                 (second (%affect-row db "anchor" "contact"))))))
    (and times (reduce #'max times))))

(defun affect-now (kernel &optional (at (now)))
  "The modulators and drives as of AT: two objects of name -> value, and a
third of drive name -> target for drives that have one."
  (let* ((db (kernel-db kernel))
         (modulators (obj)) (drives (obj)) (targets (obj))
         (spoke (%last-contact db)))
    (loop for name being the hash-keys of +modulator-defaults+
          do (setf (gethash name modulators) (%affect-current db "modulator" name at)))
    (when spoke
      (setf (gethash "social_need" modulators)
            (max (gethash "social_need" modulators) (social-saturation (- at spoke) (%affect-dials db "affect.modulators")))))
    (loop for name being the hash-keys of +drive-defaults+
          for target = (third (%affect-row db "drive" name))
          do (setf (gethash name drives) (%affect-current db "drive" name at))
             (when target (setf (gethash name targets) target)))
    (values modulators drives targets)))

(defun body-feeling (kernel &optional (at (now)))
  "The agent's feeling as a body needs it (bead v3-baw.1.1): an object of
five numbers, each to two decimal places so a view does not twitch with
noise. arousal, boredom, curiosity and social_need run 0 to 1; valence -1 to
1. This is the declared read for a plug-in; the modulator and drive tables
behind it may change."
  (multiple-value-bind (modulators drives) (affect-now kernel at)
    (flet ((n (table name lo) (/ (round (* 100 (%clamp (or (gethash name table) 0) lo 1))) 100d0)))
      (obj "arousal" (n modulators "arousal" 0) "valence" (n modulators "valence" -1)
           "boredom" (n modulators "boredom" 0) "curiosity" (n drives "curiosity" 0)
           "social_need" (n modulators "social_need" 0)))))

(defun %sorted-pairs (table)
  (sort (loop for k being the hash-keys of table using (hash-value v) collect (cons k v))
        #'string< :key #'car))

(defun %level-word (value)
  (cond ((< value 0.2d0) "very low") ((< value 0.4d0) "low")
        ((< value 0.6d0) "moderate") ((< value 0.8d0) "high") (t "very high")))

(defun %affect-meaning (name value)
  (if (equal name "valence")
      (cond ((<= value -0.6d0) "very negative") ((< value -0.2d0) "negative")
            ((<= value 0.2d0) "neutral") ((< value 0.6d0) "positive") (t "very positive"))
      (format nil "~a ~a" (%level-word value)
              (cdr (assoc name '(("arousal" . "activation") ("boredom" . "boredom")
                                ("certainty" . "felt certainty") ("competence" . "felt competence")
                                ("social_need" . "need for connection")) :test #'equal)))))

(defun %affect-trend (value future)
  ;; The derivative sign, not a claim about a remembered emotional episode.
  (cond ((> (- future value) 0.00001d0) "rising")
        ((< (- future value) -0.00001d0) "settling") (t "steady")))

(defun render-affect (kernel &key (include-targets t) (numbers t))
  "Numbers plus deterministic meaning and passive one-minute direction;
without NUMBERS, the meaning and direction alone (for prose written from it)."
  (let* ((at (now)) (db (kernel-db kernel))
         (md (%affect-dials db "affect.modulators")) (dd (%affect-dials db "affect.drives"))
         (spoke (%last-contact db)))
    (multiple-value-bind (modulators drives targets) (affect-now kernel at)
      (format nil "Affect/process state (not an external fact): ~{~a~^; ~}~%Drives (unmet desires, not instructions): ~{~a~^; ~}"
              (mapcar (lambda (p)
                        (let ((future (modulator-drift (cdr p) 60 (car p) md)))
                          (when (and spoke (equal "social_need" (car p)))
                            (setf future (max future (social-saturation (- (+ at 60) spoke) md))))
                          (format nil "~a~:[~*~;=~,2f~] (~a; ~a)" (car p) numbers (cdr p) (%affect-meaning (car p) (cdr p))
                                  (%affect-trend (cdr p) future))))
                      (%sorted-pairs modulators))
              (mapcar (lambda (p)
                        (let ((target (and include-targets (%resolve-drive-target db (gethash (car p) targets)))))
                          (format nil "~a~:[~*~;=~,2f~]~@[ (about ~a)~] (~a unmet desire; ~a)"
                                  (car p) numbers (cdr p) (and target (if (> (length target) 80)
                                                                          (concatenate 'string (subseq target 0 77) "...")
                                                                          target))
                                  (%level-word (cdr p))
                                  (%affect-trend (cdr p) (drive-drift (cdr p) 60 (car p) dd)))))
                      (%sorted-pairs drives))))))

(define-slot-source :state (kernel request max)
  (let* ((aud (or (getf request :audience) "operator"))
         (op-p (equal "operator" aud))
         (affect (render-affect kernel :include-targets op-p))
         (pressure (ignore-errors (funcall 'render-commitment-pressure kernel :names op-p)))
         (base (if pressure (format nil "~a~%~a" affect pressure) affect))
         (text (or (loop for lim in '(3 2 1)
                         for res = (render-affect-residue kernel aud :limit lim)
                         for cand = (if res (format nil "~a~%~a" base res) base)
                         when (<= (estimate-tokens cand) max) return cand)
                   base)))
    ;; Keep the ten meanings in hand even when several private targets are long.
    (when (> (estimate-tokens text) max)
      (setf text (render-affect kernel :include-targets nil)))
    (when (<= (estimate-tokens text) max)
      (list (list text (estimate-tokens text))))))

;;; Affect as routing signals (spec §17.2): chat can choose its model by
;;; arousal, valence and the rest, and by the drives.

(setf *route-signals*
      (lambda (kernel thought)
        (declare (ignore thought))
        (multiple-value-bind (modulators drives) (affect-now kernel)
          (maphash (lambda (k v) (setf (gethash k modulators) v)) drives)
          modulators)))

;;; Thoughts move their own state

(define-tool "feel"
  :description "Record a change in how I feel or what I want, when something has moved me. Incoming messages may already have been semantically appraised; do not repeat the same adjustment merely by rereading them. changes: modulator nudges such as {\"arousal\": 0.1, \"valence\": -0.05}; trigger: a drive that has been stirred (curiosity or closure), with what it is about; satisfied: a drive that has been met."
  :parameters (obj "type" "object"
                   "properties" (obj "changes" (obj "type" "object")
                                     "trigger" (obj "type" "string")
                                     "about" (obj "type" "string")
                                     "satisfied" (obj "type" "string")
                                     "cause" (obj "type" "string"))
                   "required" (list "cause"))
  :run (lambda (kernel id args)
         (let* ((changes (obj-get args "changes")) (said '())
                (trow (and id (ignore-errors (thought-row kernel id))))
                (aud (or (and trow (thought-reading-audience trow)) "operator"))
                (sens (if (equal aud "operator") "operator-only" "peers")))
           (when (hash-table-p changes)
             (let ((kept (obj)))
               (maphash (lambda (k v)
                          (when (and (realp v) (nth-value 1 (gethash k +modulator-defaults+)))
                            (setf (gethash k kept) (%clamp v -0.3 0.3))))
                        changes)
               (when (plusp (hash-table-count kept))
                 (let* ((cause (obj-get args "cause" ""))
                        (ev (append! kernel "affect.moved" (obj "changes" kept "cause" cause "thought_id" id)))
                        (parts (loop for k being the hash-keys of kept using (hash-value v)
                                     collect (format nil "~a=~,2@f" k v)))
                        (peak (loop for v being the hash-values of kept maximize (abs v))))
                   (ignore-errors
                     (when (plusp (length cause))
                       (note-affect-residue kernel :audience aud :sensitivity sens
                                            :origin-kind "agent-feel"
                                            :direction (format nil "~{~a~^, ~}" parts)
                                            :intensity (min 1d0 (max 0.35d0 (* 4d0 peak)))
                                            :half-life-s 43200
                                            :cause cause
                                            :source-event-id (and ev (event-id ev)))))
                   (ignore-errors
                     (when (fboundp 'note-now-signal)
                       (funcall 'note-now-signal kernel :kind "affect" :source-kind "feel"
                                :source-event-id (and ev (event-id ev))
                                :audience aud :sensitivity sens
                                :salience 0.65d0 :half-life-s 7200
                                :summary (format nil "Felt shift (~{~a~^, ~})~@[ — ~a~]"
                                                 parts (and (plusp (length cause)) cause))))))
                 (push "moved" said))))
           (let ((d (obj-get args "trigger")))
             (when (and d (nth-value 1 (gethash d +drive-defaults+)))
               (let* ((amount (%drive-option (%affect-dials (kernel-db kernel) "affect.drives") d "trigger_amount" 0.4))
                      (about (obj-get args "about"))
                      (ev (append! kernel "drive.triggered" (obj "drive" d "amount" amount "target" about "thought_id" id))))
                 (ignore-errors
                   (let ((cause (or (and (stringp about) (plusp (length about)) about) (obj-get args "cause" ""))))
                     (when (and (stringp cause) (plusp (length cause)))
                       (note-affect-residue kernel :audience aud :sensitivity sens
                                            :origin-kind "agent-feel"
                                            :direction (format nil "~a=stirred" d)
                                            :intensity amount
                                            :half-life-s 28800
                                            :cause cause
                                            :source-event-id (and ev (event-id ev)))))))
               (push (format nil "~a stirred" d) said)))
           (let ((d (obj-get args "satisfied")))
             (when (and d (nth-value 1 (gethash d +drive-defaults+)))
               (let ((ev (append! kernel "drive.satisfied" (obj "drive" d "thought_id" id))))
                 (ignore-errors
                   (when (fboundp 'note-now-signal)
                     (funcall 'note-now-signal kernel :kind "affect" :source-kind "feel"
                              :source-event-id (and ev (event-id ev))
                              :audience aud :sensitivity sens
                              :salience 0.55d0 :half-life-s 7200
                              :summary (format nil "Drive met: ~a" d)))))
               (push (format nil "~a met" d) said)))
           (if said
               (format nil "Noted (~{~a~^, ~}).~%~a" (reverse said) (render-affect kernel :include-targets (equal "operator" aud)))
               "Nothing changed: name modulators (arousal, valence, certainty, competence, boredom, social_need) or drives (connection, curiosity, closure, appreciation)."))))
