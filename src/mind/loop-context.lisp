(in-package #:pai-v3.mind)

;;; One-loop Stage 4: Context from the Situation + Unified Hearer-Tier Rule
;;; (docs/design/one-loop.md, lines 450-512).
;;;
;;; Behind setting `loop.context` (default nil) for staged Specter -> Aria ->
;;; Angel rollout.
;;;
;;; Invariants:
;;; 1. One read of the live hearer tier per step (`*step-hearer-tier*`, Angel
;;;    2026-12-06): both the tool gate (`tool-available-p`) and the context gate
;;;    (`slot-audience-allowed-p` / `thought-frame`) read the exact same tier
;;;    bound at the start of each step, so they can never fall out of step.
;;; 2. Fail closed: unknown or stale presence, or any non-household hearer,
;;;    resolves to "outside" — zero private slots, zero private tools, and
;;;    direct speech from a private-context thought is refused.
;;; 3. Mid-focus hearer change: `thought-frame` keys its cache by both tools
;;;    and `*step-hearer-tier*`, so a guest arriving mid-focus immediately
;;;    re-filters context on the next step.
;;; 4. Unified `:situation` slot: renders `situation-render` across places so
;;;    the agent carries one continuous lived present.

(define-setting "loop.context"
  :type :boolean :default nil :group "Continuity"
  :description "Assemble context from the live situation and enforce the unified household/outside hearer-tier rule across context, tools, and speech (one-loop stage 4).")

(defvar *step-hearer-tier* nil
  "Live hearer tier for the current step: \"household\" | \"outside\" | NIL (unbound).")

(defun loop-context-enabled-p (kernel)
  (and kernel
       (or (eq t (ignore-errors (setting kernel "loop.enabled")))
           (eq t (ignore-errors (setting kernel "loop.context"))))))

(defun effective-recall-audience (kernel audience)
  "Audience used for passive recall and recent activity. When Stage 4
loop.context is enabled and every live hearer is household, a shared household
place may passively draw on operator recollection/activity; the instant an
outside hearer is present (*step-hearer-tier* = \"outside\"), falls back
strictly to AUDIENCE."
  (if (and (loop-context-enabled-p kernel)
           (equal *step-hearer-tier* "household")
           (non-operator-audience-p audience))
      "operator"
      audience))

(defun thought-place-name (thought)
  "Map THOUGHT's audience to a situation place name, or NIL for private/operator-only."
  (let ((aud (and thought (getf thought :audience))))
    (cond ((not (stringp aud)) nil)
          ((equal aud "operator") nil)
          ((room-audience-p aud) "room")
          ((uiop:string-prefix-p "place:" aud) (subseq aud 6))
          (t aud))))

(defun resolve-step-hearer-tier (kernel thought)
  "Read the live hearer tier ONCE at the start of a step.
Operator-only private thoughts -> \"household\".
Shared places -> `situation-hearers` tier (fails closed to \"outside\" when
unknown, stale, or any outside hearer is present).
Unknown/external audiences -> \"outside\"."
  (let ((aud (and thought (getf thought :audience))))
    (cond
      ((null thought) "outside")
      ((equal aud "operator") "household")
      ((and kernel (room-audience-p aud))
       (let ((h (ignore-errors (situation-hearers kernel "room"))))
         (if (and (hash-table-p h) (equal "household" (obj-get h "tier")))
             "household"
             "outside")))
      ((and kernel (stringp aud) (uiop:string-prefix-p "place:" aud))
       (let ((h (ignore-errors (situation-hearers kernel (subseq aud 6)))))
         (if (and (hash-table-p h) (equal "household" (obj-get h "tier")))
             "household"
             "outside")))
      (t "outside"))))

(defun hearer-tier-speech-allowed-p (kernel thought &key (place "room"))
  "Fail-closed speech gate (one-loop stage 4): returns T when what THOUGHT had
in view is permitted for everyone who can hear PLACE right now.
If THOUGHT had private/household context in view and PLACE's live hearers are
now \"outside\" (e.g. a guest arrived mid-thought), returns NIL."
  (if (not (loop-context-enabled-p kernel))
      t
      (let* ((live (ignore-errors (situation-hearers kernel place)))
             (live-tier (if (and (hash-table-p live) (equal "household" (obj-get live "tier")))
                            "household"
                            "outside"))
             (had-private (or (equal (getf thought :audience) "operator")
                              (equal *step-hearer-tier* "household"))))
        (or (equal live-tier "household")
            (not had-private)))))

;;; Unified :situation slot source (safe for :any; respects *step-hearer-tier*)

(define-slot-source :situation (kernel request max)
  (let* ((aud (getf request :audience))
         (place (cond ((equal aud "operator") "room")
                      ((room-audience-p aud) "room")
                      ((and (stringp aud) (uiop:string-prefix-p "place:" aud)) (subseq aud 6))
                      (t "room")))
         (tier (or *step-hearer-tier*
                   (if (equal aud "operator") "household" "outside")))
         (hearers (ignore-errors (situation-hearers kernel place)))
         (rendered (ignore-errors (situation-render kernel :place place :hearers hearers)))
         (lines '()))
    (when (and (stringp rendered) (plusp (length rendered)))
      (push rendered lines))
    ;; Paused focus continuity: visible ONLY when every hearer is household.
    (when (equal tier "household")
      (let ((bms (ignore-errors (stream-paused-bookmarks kernel :limit 3))))
        (dolist (bm bms)
          (push (format nil "paused focus (~a): ~a [paused because: ~a]"
                        (obj-get bm "focus_id")
                        (obj-get bm "intent")
                        (obj-get bm "why"))
                lines))))
    (when lines
      (let ((txt (format nil "~{~a~^~%~}" (nreverse lines))))
        (list (list txt (estimate-tokens txt)))))))

;;; Unified Stage 4 context profile: situation + focus, filtered by hearer tier.

(define-context-profile "situation-focus"
  :slots ((:myself       :max 120   :source :myself       :title "About me, lately")
          (:reality      :max 200   :source :reality      :title "Where I stand")
          (:close        :max 500   :source :close        :title "Those I am close to")
          (:summary      :max 2500  :source :summary      :title "Earlier, in summary")
          (:conclusions  :max 800   :source :conclusions  :title "What I have concluded lately (newer than the summary)")
          (:carried      :max 700   :source :carried      :title "Things I am carrying for the operator")
          (:needs        :max 400   :source :needs        :title "What I understand the operator needs")
          (:docket       :max 600   :source :docket       :title "Work I am keeping")
          (:concerns     :max 600   :source :concerns     :title "What I am looking into")
          (:aims         :max 400   :source :aims         :title "What I'm working towards")
          (:activity     :max 12000 :source :activity     :title "What I have been doing")
          (:dialogue     :max 4000  :source :dialogue     :title "Conversation" :order :oldest-first :as-messages t)
          (:forum        :max 600   :source :forum        :title "From the crew forum, where the operator took part")
          (:recollection :max 4000  :source :recollection :title "What comes to mind")
          (:seen         :max 300   :source :seen         :title "Images I have seen lately")
          (:scheduled    :max 400   :source :scheduled    :title "Coming up")
          (:present      :max 300   :source :present      :title "The operator's day")
          (:stream       :max 500   :source :stream       :title "What I noticed between thoughts")
          (:restricted   :max 200   :source :restricted   :title "Not for this audience")
          (:state        :max 300   :source :state        :title "How I am")
          (:situation    :max 450   :source :situation    :title "Current situation")
          (:where-i-am   :max 450   :source :where-i-am   :title "Where I am")
          (:left         :max 400   :source :left-note    :title "Left from last time")
          (:underway     :max 350   :source :underway     :title "What I am in the middle of")
          (:clock        :max 240   :source :clock        :title "Now")
          (:turn         :max 420   :source :turn         :title "Before you answer")))
