(in-package #:pai-v3.mind)

;;; Current-situation projection (docs/design/one-loop.md, stage 2; Gemini, 2026-12-06).
;;;
;;; Domain-agnostic System-1 working projection over recorded bus envelopes
;;; (present-only; replayable from recorded bus envelopes, not from the ledger):
;;; - Pure core: (situation-fold state percept verdict now) and
;;;   (situation-decay state now gap) take explicit NOW and never mutate STATE,
;;;   never perform network I/O, and never touch the ledger.
;;; - Kernel seam for src/api/loop.lisp:
;;;     situation-ingest     folds a bus percept (running perceptors internally
;;;                          when verdict is NIL so the loop stays decoupled)
;;;     situation-tick       applies decay against heartbeat's latest-gap
;;;     situation-pending    closed-field focus candidates (never open-questions)
;;;     situation-hearers    live hearer set + tier (household | outside, fail-closed)
;;;     situation-mark-taken marks a candidate ref taken so it is not offered twice
;;;     situation-render     compact text for :where-i-am / situation context
;;; - Also owns the ephemeral room-sensation episode ring & scratch open-question
;;;   lifecycle migrated out of space.lisp.

(defparameter +situation-max-episodes+ 12)
(defparameter +situation-max-pending+ 32)
(defparameter +situation-max-taken+ 128)
(defparameter +situation-pending-ttl-seconds+ 600)
(defparameter +situation-taken-ttl-seconds+ 1800)

(defparameter *room-sensation-ttl-seconds* 180)
(defparameter *room-sensation-max* 6)
(defparameter *room-open-question-ttl-seconds* 120
  "Seconds a scratch open question stays open before lazy expiry on ingest/render.")

(defstruct (situation-state (:copier %shallow-copy-situation))
  (places (make-hash-table :test #'equal))
  (episodes '())
  (pending '())
  (taken (make-hash-table :test #'equal))
  (last-escalate (make-hash-table :test #'equal))
  (episode-seq 0)
  (last-gap-to nil)
  (world-epoch nil)
  (last-resolved-count 0)
  (last-expired-count 0))

(defun make-empty-situation (&key world-epoch)
  "Create a fresh empty situation state."
  (make-situation-state :world-epoch world-epoch))

(defun %copy-hash-shallow (ht)
  (let ((out (make-hash-table :test (hash-table-test ht))))
    (maphash (lambda (k v) (setf (gethash k out) v)) ht)
    out))

(defun %copy-place-entry (entry)
  (list :members (copy-tree (getf entry :members))
        :updated-at (getf entry :updated-at)
        :stale-p (getf entry :stale-p)))

(defun %clone-situation (state)
  (let ((s (or state (make-empty-situation)))
        (places (make-hash-table :test #'equal)))
    (maphash (lambda (k v) (setf (gethash k places) (%copy-place-entry v)))
             (situation-state-places s))
    (make-situation-state
     :places places
     :episodes (mapcar (lambda (e)
                         (let ((ep (copy-list e)))
                           (when (getf ep :open-question)
                             (setf (getf ep :open-question) (copy-list (getf ep :open-question))))
                           ep))
                       (situation-state-episodes s))
     :pending (mapcar #'copy-list (situation-state-pending s))
     :taken (%copy-hash-shallow (situation-state-taken s))
     :last-escalate (%copy-hash-shallow (situation-state-last-escalate s))
     :episode-seq (situation-state-episode-seq s)
     :last-gap-to (situation-state-last-gap-to s)
     :world-epoch (situation-state-world-epoch s)
     :last-resolved-count 0
     :last-expired-count 0)))

(defun %sit-tier (v)
  "Fail-closed tier: only exact \"household\" is household; everything else is \"outside\"."
  (if (and (stringp v) (string-equal v "household")) "household" "outside"))

(defun %sit-role (v)
  (let ((tok (and (stringp v) (%bus-token v))))
    (or tok "unknown")))

(defun %sit-verdict-string (verdict)
  (cond ((or (eq verdict :escalate) (and (stringp verdict) (string-equal verdict "escalate"))) "escalate")
        ((or (eq verdict :somatic-only) (and (stringp verdict) (string-equal verdict "somatic-only"))) "somatic-only")
        (t nil)))

(defun %sit-occurred-ut (percept now-s)
  (let ((occ (obj-get percept "occurred_at")))
    (or (and (stringp occ) (ignore-errors (parse-iso8601 occ)))
        now-s)))

(defun %sit-update-place-member (places place member-id &key name role tier present-p now-s)
  (let* ((entry (or (gethash place places)
                    (list :members '() :updated-at now-s :stale-p nil)))
         (members (getf entry :members))
         (id (and (stringp member-id) (plusp (length member-id)) member-id)))
    (setf (getf entry :updated-at) now-s
          (getf entry :stale-p) nil)
    (when id
      (let ((filtered (remove id members :key (lambda (m) (getf m :id)) :test #'string-equal)))
        (if present-p
            (setf (getf entry :members)
                  (cons (list :id id
                              :name (or (and (stringp name) (plusp (length name)) name) id)
                              :role (%sit-role role)
                              :tier (%sit-tier tier)
                              :since now-s)
                        filtered))
            (setf (getf entry :members) filtered))))
    (setf (gethash place places) entry)))

(defun %sit-expire-questions-on-state (state now-s)
  (let ((expired 0))
    (dolist (ep (situation-state-episodes state))
      (let ((oq (getf ep :open-question)))
        (when (and oq (eq (getf oq :status) :open)
                   (>= now-s (or (getf oq :expires-at) 0)))
          (setf (getf oq :status) :expired)
          (incf expired))))
    (incf (situation-state-last-expired-count state) expired)
    expired))

(defun %sit-resolve-questions-on-state (state &key who)
  (let ((resolved 0))
    (dolist (ep (situation-state-episodes state))
      (let ((oq (getf ep :open-question)))
        (when (and oq (eq (getf oq :status) :open)
                   (or (null who)
                       (and (stringp who)
                            (or (string-equal who (or (getf oq :who) ""))
                                (string-equal who (or (getf ep :from) ""))))))
          (setf (getf oq :status) :resolved)
          (incf resolved))))
    (incf (situation-state-last-resolved-count state) resolved)
    resolved))

(defun %sit-fold-contact-episode (state place kind from name part quality self-moved verdict-str now-s)
  (let* ((who-s (or (and (stringp name) (plusp (length name)) name)
                    (and (stringp from) (plusp (length from)) from)
                    "someone"))
         (part-s (or (and (stringp part) (plusp (length part)) part) "shoulder"))
         (qual-s (or (and (stringp quality) (plusp (length quality)) quality) "gentle"))
         (orig (cond (self-moved "self-generated")
                     ((and (equal kind "bumped") (equal part-s "back")) "external-unexpected")
                     (t "external-anticipated")))
         (fresh (remove-if (lambda (e) (> (- now-s (getf e :at)) *room-sensation-ttl-seconds*))
                           (situation-state-episodes state)))
         (existing (find-if (lambda (e)
                              (and (equal (getf e :place) place)
                                   (equal (getf e :kind) kind)
                                   (equal (getf e :who) who-s)
                                   (equal (getf e :part) part-s)
                                   (<= (- now-s (getf e :at)) 15)))
                            fresh)))
    (multiple-value-bind (ep rest)
        (if existing
            (let* ((id (getf existing :id))
                   (merged (list :id id :place place :kind kind :from from :who who-s
                                 :part part-s :quality qual-s :mover self-moved
                                 :origin-class orig
                                 :open-question (getf existing :open-question)
                                 :count (1+ (or (getf existing :count) 1))
                                 :first-at (or (getf existing :first-at) (getf existing :at))
                                 :at now-s)))
              (values merged (remove existing fresh :test #'eq)))
            (let* ((id (format nil "e~d" (incf (situation-state-episode-seq state))))
                   (entry (list :id id :place place :kind kind :from from :who who-s
                                :part part-s :quality qual-s :mover self-moved
                                :origin-class orig :open-question nil
                                :count 1 :first-at now-s :at now-s)))
              (values entry fresh)))
      ;; Attach scratch open question ONLY on escalated non-self-generated contact;
      ;; never on :somatic-only, never added to situation-pending.
      (when (and (equal verdict-str "escalate")
                 (not self-moved)
                 (null (getf ep :open-question)))
        (setf (getf ep :open-question)
              (list :id (format nil "oq:~a:contact-intent" (getf ep :id))
                    :episode-id (getf ep :id)
                    :kind "contact-intent"
                    :decision "observe-or-resume"
                    :who who-s
                    :status :open
                    :opened-at now-s
                    :expires-at (+ now-s *room-open-question-ttl-seconds*))))
      (let ((next (cons ep rest)))
        (setf (situation-state-episodes state)
              (subseq next 0 (min (length next) +situation-max-episodes+))))
      (getf ep :id))))

(defun %sit-pending-entry (percept verdict-str now-s)
  "Map a bus percept into a closed-field pending candidate plist, or NIL when
this percept only updates situation/hearers and is not a System-2 candidate."
  (let* ((ref (obj-get percept "observation_id"))
         (kind (obj-get percept "kind"))
         (place (or (obj-get percept "place") "unknown"))
         (tier (%sit-tier (obj-get percept "source_tier")))
         (wants (eq t (obj-get percept "wants_attention")))
         (m (or (obj-get percept "measurement") (obj)))
         (role (%sit-role (or (obj-get m "from_role")
                              (when (equal (obj-get percept "receptor") "mail") "external"))))
         (occ-ut (%sit-occurred-ut percept now-s))
         (since (iso8601 occ-ut))
         (text-ref (obj-get percept "text_ref"))
         (bulk (eq t (obj-get m "bulk"))))
    (when (and (stringp ref) (plusp (length ref)))
      (cond
        ((equal kind "heard")
         (list :ref ref
               :kind (if wants "addressed" "spoken-near")
               :place place :from-tier tier :from-role role
               :salience (if wants 0.95d0 0.60d0)
               :since since :at occ-ut
               :wants-attention (if wants t :false)
               :verdict verdict-str :text-ref text-ref))
        ((member kind '("touched" "bumped") :test #'equal)
         (let ((esc (equal verdict-str "escalate")))
           (list :ref ref
                 :kind "contact"
                 :place place :from-tier tier :from-role role
                 :salience (if esc 0.75d0 0.30d0)
                 :since since :at occ-ut
                 :wants-attention (if esc t :false)
                 :verdict verdict-str :text-ref text-ref)))
        ((member kind '("arrived" "approached" "faced-me" "sat-beside" "pin-added") :test #'equal)
         (list :ref ref
               :kind "arrival"
               :place place :from-tier tier :from-role role
               :salience (cond (bulk 0.20d0)
                               ((equal kind "arrived") 0.50d0)
                               (t 0.45d0))
               :since since :at occ-ut
               :wants-attention (if wants t :false)
               :verdict verdict-str :text-ref text-ref))
        (wants
         (list :ref ref
               :kind (or kind "event")
               :place place :from-tier tier :from-role role
               :salience 0.70d0
               :since since :at occ-ut
               :wants-attention t
               :verdict verdict-str :text-ref text-ref))
        (t nil)))))

(defun situation-fold (state percept verdict now)
  "Pure fold: (state, percept, verdict, now) -> new situation-state.
Never mutates STATE, never reads host clock, never does network I/O."
  (let* ((now-s (or now 0))
         (s (%clone-situation state))
         (epoch (and (hash-table-p percept) (obj-get percept "world_epoch"))))
    (unless (hash-table-p percept)
      (return-from situation-fold s))
    ;; World/boot epoch changed: stale pending items and presence from the prior
    ;; incarnation never carry over silently as fresh.
    (when (and (stringp epoch) (plusp (length epoch)))
      (when (and (situation-state-world-epoch s)
                 (not (equal epoch (situation-state-world-epoch s))))
        (setf (situation-state-pending s) '()
              (situation-state-episodes s) '())
        (maphash (lambda (k v)
                   (setf (getf v :stale-p) t
                         (gethash k (situation-state-places s)) v))
                 (situation-state-places s)))
      (setf (situation-state-world-epoch s) epoch))
    (%sit-expire-questions-on-state s now-s)
    (let* ((kind (obj-get percept "kind"))
           (place (or (obj-get percept "place") "unknown"))
           (tier (%sit-tier (obj-get percept "source_tier")))
           (m (or (obj-get percept "measurement") (obj)))
           (from (obj-get m "from"))
           (name (obj-get m "name"))
           (role (obj-get m "from_role"))
           (verdict-str (%sit-verdict-string verdict))
           (places (situation-state-places s)))
      ;; 1. Update live place presence / hearers (pure, from bus percepts)
      (cond
        ((equal kind "arrived")
         (when from
           (%sit-update-place-member places place from :name name :role role :tier tier
                                     :present-p t :now-s now-s)))
        ((equal kind "left")
         (when from
           (%sit-update-place-member places place from :name name :role role :tier tier
                                     :present-p nil :now-s now-s)))
        ((equal kind "presence")
         ;; Company-mode / guest-mode hearer change mid-focus (Angel stage-2 test).
         (let ((hearer-id (or from (obj-get m "member") "guest"))
               (hearer-tier (or (obj-get m "tier") tier))
               (present (not (eq (obj-get m "present") :false))))
           (%sit-update-place-member places place hearer-id
                                     :name (or name hearer-id) :role (or role "guest")
                                     :tier hearer-tier :present-p present :now-s now-s)))
        ((equal kind "heard")
         (let ((speaker-id (or from (when (equal role "operator") "operator"))))
           (when speaker-id
             (%sit-update-place-member places place speaker-id
                                       :name (or name speaker-id) :role role :tier tier
                                       :present-p t :now-s now-s)))
         (%sit-resolve-questions-on-state s :who (or name from)))
        ((equal kind "looked")
         (%sit-resolve-questions-on-state s :who nil))
        ((member kind '("touched" "bumped") :test #'equal)
         (when from
           (%sit-update-place-member places place from :name name :role role :tier tier
                                     :present-p t :now-s now-s))
         (%sit-fold-contact-episode s place kind from name
                                    (obj-get m "part") (obj-get m "quality")
                                    (eq t (obj-get m "self_moved"))
                                    verdict-str now-s))
        ((member kind '("approached" "faced-me" "sat-beside" "nearness") :test #'equal)
         (when from
           (%sit-update-place-member places place from :name name :role role :tier tier
                                     :present-p t :now-s now-s))))
      ;; 2. Update pending System-2 focus candidates (never open-questions)
      (let ((cand (%sit-pending-entry percept verdict-str now-s)))
        (when (and cand
                   (not (gethash (getf cand :ref) (situation-state-taken s)))
                   (not (find (getf cand :ref) (situation-state-pending s)
                              :key (lambda (p) (getf p :ref)) :test #'equal)))
          (let ((next (cons cand (situation-state-pending s))))
            (setf (situation-state-pending s)
                  (subseq next 0 (min (length next) +situation-max-pending+)))))))
    s))

(defun situation-decay (state now &optional gap)
  "Pure decay: expire old episodes, open questions, pending candidates, and
close stale state honestly across a heartbeat GAP (restart/suspended/stalled)."
  (let* ((now-s (or now 0))
         (s (%clone-situation state)))
    ;; Apply heartbeat gap once (if newer than last-gap-to)
    (when (and (hash-table-p gap) (plusp (or (obj-get gap "seconds") 0)))
      (let* ((gap-to-iso (obj-get gap "to"))
             (gap-to-ut (and (stringp gap-to-iso) (ignore-errors (parse-iso8601 gap-to-iso)))))
        (when (and gap-to-ut (not (equal gap-to-iso (situation-state-last-gap-to s))))
          (setf (situation-state-last-gap-to s) gap-to-iso)
          ;; Expire any open questions predating the gap
          (dolist (ep (situation-state-episodes s))
            (let ((oq (getf ep :open-question)))
              (when (and oq (eq (getf oq :status) :open)
                         (<= (or (getf ep :at) 0) gap-to-ut))
                (setf (getf oq :status) :expired)
                (incf (situation-state-last-expired-count s)))))
          ;; Drop episodes and pending candidates predating the gap
          (setf (situation-state-episodes s)
                (remove-if (lambda (ep) (<= (or (getf ep :at) 0) gap-to-ut))
                           (situation-state-episodes s))
                (situation-state-pending s)
                (remove-if (lambda (p) (<= (or (getf p :at) 0) gap-to-ut))
                           (situation-state-pending s)))
          ;; Mark places whose last update predates the gap as stale (fail-closed)
          (maphash (lambda (k v)
                     (when (<= (or (getf v :updated-at) 0) gap-to-ut)
                       (setf (getf v :stale-p) t
                             (gethash k (situation-state-places s)) v)))
                   (situation-state-places s)))))
    ;; Ordinary TTL expiry
    (%sit-expire-questions-on-state s now-s)
    (setf (situation-state-episodes s)
          (remove-if (lambda (e) (> (- now-s (or (getf e :at) 0)) *room-sensation-ttl-seconds*))
                     (situation-state-episodes s))
          (situation-state-pending s)
          (remove-if (lambda (p) (> (- now-s (or (getf p :at) 0)) +situation-pending-ttl-seconds+))
                     (situation-state-pending s)))
    ;; Prune old taken refs
    (let ((stale-refs '()))
      (maphash (lambda (k ts)
                 (when (> (- now-s (or ts 0)) +situation-taken-ttl-seconds+)
                   (push k stale-refs)))
               (situation-state-taken s))
      (dolist (k stale-refs) (remhash k (situation-state-taken s))))
    s))

;;; Kernel-facing seam (RAM scratch per agent, protected by *situations-lock*)

(defvar *situations-lock* (bt:make-lock "situations"))
(defvar *situations* (make-hash-table :test #'equal)
  "Agent id -> situation-state. Ephemeral RAM scratch; never ledger.")

(defun %get-situation-locked (aid)
  (or (gethash aid *situations*)
      (setf (gethash aid *situations*) (make-empty-situation :world-epoch (world-epoch)))))

(defun %run-perceptor-for-bus-percept (kernel percept state now-s)
  "Evaluate the registered perceptor's pattern-fn and decide-fn against STATE's
own last-escalate table (using explicit NOW-S) when loop calls
(situation-ingest kernel percept nil). Keeps loop.lisp decoupled from perceptor
code and avoids double-consuming *perceptor-last-escalate* while stage 2a's
room-sense-notice bridge still runs."
  (let* ((kind (and (hash-table-p percept) (obj-get percept "kind")))
         (m (and (hash-table-p percept) (or (obj-get percept "measurement") (obj)))))
    (when (member kind '("touched" "bumped") :test #'equal)
      (let* ((p (gethash "tactile" *perceptors*))
             (subj (%normalize-percept-subject (or (obj-get m "from") (obj-get m "name") "-")))
             (ctx (list :delta kind
                        :who (or (obj-get m "name") (obj-get m "from") "someone")
                        :part (or (obj-get m "part") "shoulder")
                        :quality (or (obj-get m "quality") "gentle")
                        :mover (eq t (obj-get m "self_moved"))))
             (last-esc (and state (gethash "tactile" (situation-state-last-escalate state))))
             (since-last (and last-esc (max 0 (- now-s last-esc)))))
        (if p
            (let* ((all (recent-percepts kernel :receptor (perceptor-receptor p) :limit 32))
                   (win (remove-if (lambda (row) (> (or (getf row :age) 0) (perceptor-window-seconds p))) all))
                   (event (list :kind "sensed" :code kind :subject subj
                                :salience 0.75d0 :numbers nil :context ctx :at now-s))
                   (features (if (perceptor-pattern-fn p)
                                 (funcall (perceptor-pattern-fn p) kernel win event)
                                 (%default-perceptor-pattern win event))))
              (multiple-value-bind (decision reason)
                  (if (perceptor-decide-fn p)
                      (funcall (perceptor-decide-fn p) kernel p win event features since-last)
                      (%default-perceptor-decide p features since-last))
                (declare (ignore reason))
                (if (eq decision :escalate) :escalate :somatic-only)))
            (if (eq t (obj-get m "self_moved")) :somatic-only :escalate))))))

(defun %record-situation-outcomes (kernel resolved expired)
  (dotimes (i (or expired 0))
    (declare (ignore i))
    (record-perceptor-outcome kernel "tactile" "expired"))
  (dotimes (i (or resolved 0))
    (declare (ignore i))
    (record-perceptor-outcome kernel "tactile" "resolved-without-model")))

(defun situation-ingest (kernel percept &optional verdict &key now)
  "Fold one bus PERCEPT into KERNEL's current situation. When VERDICT is NIL,
runs the matching perceptor internally so loop.lisp stays decoupled."
  (let* ((aid (kernel-agent-id kernel))
         (now-s (or now (now)))
         (cur-snap (bt:with-lock-held (*situations-lock*) (%get-situation-locked aid)))
         (effective-verdict (or verdict (%run-perceptor-for-bus-percept kernel percept cur-snap now-s)))
         (resolved 0)
         (expired 0)
         (next nil))
    (bt:with-lock-held (*situations-lock*)
      (let ((cur (%get-situation-locked aid)))
        (setf next (situation-fold cur percept effective-verdict now-s))
        (when (and (eq effective-verdict :escalate)
                   (hash-table-p percept)
                   (member (obj-get percept "kind") '("touched" "bumped") :test #'equal))
          (setf (gethash "tactile" (situation-state-last-escalate next)) now-s))
        (setf resolved (situation-state-last-resolved-count next)
              expired (situation-state-last-expired-count next)
              (gethash aid *situations*) next)))
    (%record-situation-outcomes kernel resolved expired)
    next))

(defun situation-tick (kernel &key now gap)
  "Advance situation decay for KERNEL against heartbeat's latest-gap."
  (let* ((aid (kernel-agent-id kernel))
         (now-s (or now (now)))
         (effective-gap (or gap (ignore-errors (latest-gap kernel))))
         (expired 0)
         (next nil))
    (bt:with-lock-held (*situations-lock*)
      (let ((cur (%get-situation-locked aid)))
        (setf next (situation-decay cur now-s effective-gap)
              expired (situation-state-last-expired-count next)
              (gethash aid *situations*) next)))
    (%record-situation-outcomes kernel 0 expired)
    next))

(defun %pending-plist->obj (p)
  (obj "ref" (getf p :ref)
       "kind" (getf p :kind)
       "place" (getf p :place)
       "from_tier" (getf p :from-tier)
       "from_role" (getf p :from-role)
       "salience" (getf p :salience)
       "since" (getf p :since)
       "wants_attention" (getf p :wants-attention)
       "verdict" (getf p :verdict)
       "text_ref" (getf p :text-ref)))

(defun situation-pending (kernel &key place now)
  "Return closed-field focus candidates for KERNEL (optionally filtered to PLACE).
Open questions are never returned here (they stay in situation-render)."
  (let* ((aid (kernel-agent-id kernel))
         (now-s (or now (now)))
         (expired 0)
         (items '()))
    (bt:with-lock-held (*situations-lock*)
      (let* ((cur (%get-situation-locked aid))
             (decayed (situation-decay cur now-s nil)))
        (setf expired (situation-state-last-expired-count decayed)
              (gethash aid *situations*) decayed
              items (loop for p in (situation-state-pending decayed)
                          when (and (or (null place) (equal (getf p :place) place))
                                    (not (gethash (getf p :ref) (situation-state-taken decayed))))
                            collect (%pending-plist->obj p)))))
    (%record-situation-outcomes kernel 0 expired)
    items))

(defun situation-mark-taken (kernel ref)
  "Mark candidate REF taken so attention/stream never offers it twice."
  (when (and (stringp ref) (plusp (length ref)))
    (let ((aid (kernel-agent-id kernel))
          (now-s (now))
          (found nil))
      (bt:with-lock-held (*situations-lock*)
        (let ((s (%get-situation-locked aid)))
          (setf found (or (not (null (find ref (situation-state-pending s)
                                           :key (lambda (p) (getf p :ref)) :test #'equal)))
                          (not (null (gethash ref (situation-state-taken s))))))
          (setf (gethash ref (situation-state-taken s)) now-s
                (situation-state-pending s)
                (remove ref (situation-state-pending s)
                        :key (lambda (p) (getf p :ref)) :test #'equal))))
      found)))

(defun situation-taken-p (kernel ref)
  "True when REF was taken in this run (see situation-mark-taken)."
  (and (stringp ref)
       (bt:with-lock-held (*situations-lock*)
         (not (null (gethash ref (situation-state-taken (%get-situation-locked (kernel-agent-id kernel)))))))))

(defun situation-hearers (kernel place)
  "Live hearer set and lowest tier present for PLACE (household | outside).
Pure read over folded bus state; fails closed to \"outside\" when unknown,
stale after a gap, or when any non-household hearer is present."
  (let ((aid (kernel-agent-id kernel))
        (p (or (and (stringp place) place) "unknown")))
    (bt:with-lock-held (*situations-lock*)
      (let* ((s (%get-situation-locked aid))
             (entry (gethash p (situation-state-places s))))
        (if (or (null entry) (getf entry :stale-p))
            (obj "tier" "outside" "members" '())
            (let* ((members (getf entry :members))
                   (any-outside (or (null members)
                                    (some (lambda (m) (not (equal (getf m :tier) "household")))
                                          members)))
                   (tier (if any-outside "outside" "household")))
              (obj "tier" tier
                   "members" (mapcar (lambda (m)
                                       (obj "id" (getf m :id)
                                            "name" (getf m :name)
                                            "role" (getf m :role)
                                            "tier" (getf m :tier)))
                                     members))))))))

(defun situation-render (kernel &key place focus hearers now)
  "Compact text summary of current situation (hearers, active contact episodes,
at most one scratch open question) for context assembly / :where-i-am."
  (declare (ignore focus))
  (let* ((aid (kernel-agent-id kernel))
         (now-s (or now (now)))
         (h (or hearers (and place (situation-hearers kernel place))))
         (lines '()))
    (when (hash-table-p h)
      (let ((tier (obj-get h "tier"))
            (members (obj-get h "members")))
        (push (format nil "hearers (~a): ~a"
                      (or tier "outside")
                      (if members
                          (format nil "~{~a~^, ~}"
                                  (mapcar (lambda (m) (or (obj-get m "name") (obj-get m "id") "someone"))
                                          members))
                          "unknown"))
              lines)))
    (bt:with-lock-held (*situations-lock*)
      (let* ((s (%get-situation-locked aid))
             (eps (remove-if-not (lambda (e)
                                   (and (or (null place) (equal (getf e :place) place))
                                        (<= (- now-s (or (getf e :at) 0)) *room-sensation-ttl-seconds*)))
                                 (situation-state-episodes s)))
             (oqs (loop for e in eps
                        for oq = (getf e :open-question)
                        when (and oq (eq (getf oq :status) :open)
                                  (< now-s (or (getf oq :expires-at) 0)))
                          collect oq)))
        (when eps
          (push (format nil "recent_episodes: ~{~a~^; ~}"
                        (mapcar (lambda (e)
                                  (format nil "~a (~a ~a ~a~:[~; x~:*~d~])"
                                          (getf e :id) (getf e :who) (getf e :kind) (getf e :part)
                                          (and (> (or (getf e :count) 1) 1) (getf e :count))))
                                eps))
                lines))
        (when oqs
          (let ((first-oq (first oqs)))
            (push (format nil "open_question: ~a (episode=~a, who=~a, decision=~a)~a"
                          (getf first-oq :kind) (getf first-oq :episode-id)
                          (getf first-oq :who) (getf first-oq :decision)
                          (if (> (length oqs) 1) (format nil " [other_questions=~d]" (1- (length oqs))) ""))
                  lines)))))
    (when lines
      (format nil "~{~a~^~%~}" (nreverse lines)))))

;;; Migrated room-sensation episode ring & scratch open-question helpers
;;; (moved from src/mind/space.lisp so space.lisp stays under 1,200 lines while
;;; preserving 100% compatibility with existing room-client & mind-space callers).

(defvar *room-sensations-lock* (bt:make-lock "room-sensations"))
(defvar *room-sensations* (make-hash-table :test #'equal)
  "Ephemeral per-agent ring of recent room tactile episodes (touched/bumped)
shown in :where-i-am so residents always see recent contact in their turn
context even during active conversation or notice cooldown. Zero ledger writes.")
(defvar *room-episode-seq* (make-hash-table :test #'equal)
  "Ephemeral per-agent monotonic episode counter (e1, e2, ...).")

(defun %expire-room-questions-locked (aid now-s)
  "Lazily expire any :open scratch questions past :expires-at (nothing ticks;
expiry never wakes a thought). Must be called under *room-sensations-lock*.
Returns number of newly expired questions."
  (let ((expired 0))
    (dolist (e (gethash aid *room-sensations*))
      (let ((oq (getf e :open-question)))
        (when (and oq (eq (getf oq :status) :open)
                   (>= now-s (or (getf oq :expires-at) 0)))
          (setf (getf oq :status) :expired)
          (incf expired))))
    expired))

(defun %record-expired-questions (kernel count)
  (dotimes (i (or count 0))
    (declare (ignore i))
    (record-perceptor-outcome kernel "tactile" "expired")))

(defun %record-room-sensation (kernel delta who part quality &key mover origin-class)
  "Fold a tactile room contact into the ephemeral per-agent episode ring
(zero ledger writes). Repeated hits from the same WHO + DELTA + PART within 15s
aggregate into one situated episode (id, count, first-at, last-at, origin-class).
Returns the episode id (e.g. \"e1\")."
  (when (member delta '("touched" "bumped") :test #'equal)
    (let* ((aid (kernel-agent-id kernel))
           (now-s (now))
           (who-s (or who "someone"))
           (part-s (or part "shoulder"))
           (qual-s (or quality "gentle"))
           (orig (or origin-class
                     (cond (mover "self-generated")
                           ((and (equal delta "bumped") (equal part-s "back")) "external-unexpected")
                           (t "external-anticipated"))))
           (expired 0)
           (ep-id nil))
      (bt:with-lock-held (*room-sensations-lock*)
        (setf expired (%expire-room-questions-locked aid now-s))
        (let* ((cur (gethash aid *room-sensations*))
               (fresh (remove-if (lambda (e) (> (- now-s (getf e :at)) *room-sensation-ttl-seconds*)) cur))
               (existing (find-if (lambda (e)
                                    (and (equal (getf e :delta) delta)
                                         (equal (getf e :who) who-s)
                                         (equal (getf e :part) part-s)
                                         (<= (- now-s (getf e :at)) 15)))
                                  fresh)))
          (if existing
              (let* ((id (or (getf existing :id)
                             (format nil "e~d" (incf (gethash aid *room-episode-seq* 0)))))
                     (merged (list :id id :delta delta :who who-s :part part-s :quality qual-s
                                   :mover mover :origin-class orig
                                   :open-question (getf existing :open-question)
                                   :count (1+ (or (getf existing :count) 1))
                                   :first-at (or (getf existing :first-at) (getf existing :at))
                                   :at now-s)))
                (setf (gethash aid *room-sensations*)
                      (cons merged (remove existing fresh :test #'eq))
                      ep-id id))
              (let* ((id (format nil "e~d" (incf (gethash aid *room-episode-seq* 0))))
                     (entry (list :id id :delta delta :who who-s :part part-s :quality qual-s
                                  :mover mover :origin-class orig
                                  :open-question nil
                                  :count 1 :first-at now-s :at now-s))
                     (next (cons entry fresh)))
                (setf (gethash aid *room-sensations*)
                      (subseq next 0 (min (length next) *room-sensation-max*))
                      ep-id id)))))
      (%record-expired-questions kernel expired)
      ep-id)))

(defun %latest-room-episode-id (kernel)
  "Return the most recent tactile episode id for KERNEL, or NIL."
  (bt:with-lock-held (*room-sensations-lock*)
    (let ((first-ep (first (gethash (kernel-agent-id kernel) *room-sensations*))))
      (and first-ep (getf first-ep :id)))))

(defun %open-room-question (kernel episode-id &key (kind "contact-intent") (decision "observe-or-resume") who ttl)
  "Attach a scratch open-question decision pointer to EPISODE-ID (never called on
:somatic-only episodes; never wakes a thought; never replaces concern raising)."
  (when (and (stringp episode-id) (plusp (length episode-id)))
    (let* ((aid (kernel-agent-id kernel))
           (now-s (now))
           (life (max 5 (or ttl *room-open-question-ttl-seconds*)))
           (expired 0)
           (opened nil))
      (bt:with-lock-held (*room-sensations-lock*)
        (setf expired (%expire-room-questions-locked aid now-s))
        (let ((ep (find episode-id (gethash aid *room-sensations*) :key (lambda (e) (getf e :id)) :test #'equal)))
          (when (and ep (null (getf ep :open-question)))
            (let ((oq (list :id (format nil "oq:~a:~a" episode-id kind)
                            :episode-id episode-id
                            :kind kind
                            :decision decision
                            :who (or who (getf ep :who))
                            :status :open
                            :opened-at now-s
                            :expires-at (+ now-s life))))
              (setf (getf ep :open-question) oq
                    opened oq)))))
      (%record-expired-questions kernel expired)
      opened)))

(defun %resolve-room-questions (kernel &key who speaker)
  "Cheaply resolve matching :open scratch questions (e.g. on subsequent speech
from WHO/SPEAKER or when she calls look) without invoking a model. Records
\"resolved-without-model\" on the \"perceptor\" receptor."
  (let* ((aid (kernel-agent-id kernel))
         (now-s (now))
         (expired 0)
         (resolved 0))
    (bt:with-lock-held (*room-sensations-lock*)
      (setf expired (%expire-room-questions-locked aid now-s))
      (dolist (e (gethash aid *room-sensations*))
        (let ((oq (getf e :open-question)))
          (when (and oq (eq (getf oq :status) :open)
                     (or (and (null who) (null speaker))
                         (and (stringp who) (string-equal who (or (getf oq :who) "")))
                         (and (stringp speaker) (string-equal speaker (or (getf oq :who) "")))))
            (setf (getf oq :status) :resolved)
            (incf resolved)))))
    (%record-expired-questions kernel expired)
    (dotimes (i resolved)
      (declare (ignore i))
      (record-perceptor-outcome kernel "tactile" "resolved-without-model"))
    resolved))

(defun %active-room-questions (kernel)
  "Return currently :open (unexpired) scratch questions for KERNEL, newest first.
Lazily expires any overdue questions on read without waking a thought."
  (let ((aid (kernel-agent-id kernel))
        (now-s (now))
        (expired 0)
        (open '()))
    (bt:with-lock-held (*room-sensations-lock*)
      (setf expired (%expire-room-questions-locked aid now-s))
      (setf open
            (loop for e in (gethash aid *room-sensations*)
                  for oq = (getf e :open-question)
                  when (and oq (eq (getf oq :status) :open))
                    collect oq)))
    (%record-expired-questions kernel expired)
    open))

(defun %recent-room-sensations (kernel)
  (let* ((aid (kernel-agent-id kernel))
         (now-s (now))
         (expired 0)
         (items (bt:with-lock-held (*room-sensations-lock*)
                  (setf expired (%expire-room-questions-locked aid now-s))
                  (let* ((cur (gethash aid *room-sensations*))
                         (fresh (remove-if (lambda (e) (> (- now-s (getf e :at)) *room-sensation-ttl-seconds*)) cur)))
                    (setf (gethash aid *room-sensations*) fresh)
                    fresh))))
    (%record-expired-questions kernel expired)
    (loop for e in items
          for ep-id = (getf e :id)
          for at-s = (getf e :at)
          for age = (max 0 (- now-s at-s))
          for cnt = (or (getf e :count) 1)
          for phase = (cond ((<= age 8) "active")
                            ((<= age 20) "orienting")
                            (t "resolved"))
          for orig = (or (getf e :origin-class) "external-anticipated")
          for stamp = (let ((iso (iso8601 at-s)))
                        (or (ignore-errors (local-stamp kernel iso)) iso))
          for who = (getf e :who)
          for part = (getf e :part)
          for qual = (getf e :quality)
          for mult = (if (> cnt 1) (format nil " x~d" cnt) "")
          for tag = (if ep-id (format nil "~a, ~a, ~a" ep-id orig phase) (format nil "~a, ~a" orig phase))
          collect (cond
                    ((and (equal (getf e :delta) "bumped") (getf e :mover))
                     (format nil "you bumped into ~a (~a)~a [~a] at ~a (~ds ago)" who part mult tag stamp age))
                    ((equal (getf e :delta) "bumped")
                     (format nil "~a bumped your ~a~a [~a] at ~a (~ds ago)" who part mult tag stamp age))
                    ((and (equal qual "brush") (equal part "hair"))
                     (format nil "~a brushed your hair~a [~a] at ~a (~ds ago)" who mult tag stamp age))
                    ((equal qual "tap")
                     (format nil "~a tapped your ~a~a [~a] at ~a (~ds ago)" who part mult tag stamp age))
                    (t
                     (format nil "~a gently touched your ~a~a [~a] at ~a (~ds ago)" who part mult tag stamp age))))))
