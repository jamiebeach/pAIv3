(in-package #:pai-v3.mind)

;;; Generic first-person semantic spatial map (bead v3-u6g).
;;;
;;; Place-agnostic, sensor-agnostic spatial memory in each agent's own ledger:
;;; works identically for virtual 3D rooms today and physical embodiment
;;; (e.g. mobile camera/rover) in the future.
;;;
;;; Design invariants (refined with crew forum review, 2026-12-09):
;;; 1. Strictly first-person: each agent owns its own spatial_landmarks table;
;;;    never creates a shared transcript of others' speech.
;;; 2. Single declared authority per fact class:
;;;    - Static geometry (x, z, kind, label): updated by map/odometry/sensor
;;;      feeds, always stamped with geom_at.
;;;    - Dynamic contents (dyn_summary, e.g. board pins, notes): updated ONLY
;;;      by direct observation sources (self:look, self:examine, sensor:camera),
;;;      never overwritten or cleared by coarse place:map snapshots.
;;; 3. Unconditional dated memory marker on dynamic observations: every dynamic
;;;    summary renders as memory of then, never as live now.
;;; 4. Pose provenance: facing_view declares its pose source and flags when
;;;    room/sensor pose and local body pose disagree.

(defparameter +spatial-fact-class-authorities+
  '(("geometry" . ("place:map" "odometry"))
    ("contents" . ("self:look" "self:examine" "sensor:camera" "direct"))
    ("pose"     . ("room-state" "room:pose" "body:pose" "local-body")))
  "Declared single authority per spatial fact class (bead v3-u6g.1).")

(defun spatial-fact-class-authority (fact-class)
  "Return the list of declared authoritative sources for FACT-CLASS."
  (cdr (assoc (string-downcase (or fact-class ""))
              +spatial-fact-class-authorities+ :test #'string=)))

(define-event-type "spatial.landmark.observed"
  :schema (("place" :string)
           ("landmark_id" :string)
           ("label" :string)
           ("kind" :string)
           ("stability" :string)          ; "static" | "dynamic"
           ("source" :string)             ; "place:map" | "self:look" | "self:examine" | "sensor:camera" | "odometry"
           ("fact_class" :string :optional) ; "geometry" | "contents" | "pose"
           ("authority" :string :optional)  ; declared authoritative feed for fact_class
           ("x" :number :optional)
           ("z" :number :optional)
           ("summary" :string :optional)))

(defun %direct-spatial-source-p (source)
  "True when SOURCE is a direct first-person observation authoritative for
dynamic landmark contents (never overwritten by coarse place:map)."
  (and (stringp source)
       (or (uiop:string-prefix-p "self:" source)
           (uiop:string-prefix-p "sensor:" source)
           (equal source "direct"))))

(defun %reduce-spatial-landmark (db event)
  (let* ((p (event-payload event))
         (place (obj-get p "place"))
         (lid (obj-get p "landmark_id"))
         (label (or (obj-get p "label") lid))
         (kind (or (obj-get p "kind") "object"))
         (stability (if (equal (obj-get p "stability") "dynamic") "dynamic" "static"))
         (source (or (obj-get p "source") "place:map"))
         (x (obj-get p "x"))
         (z (obj-get p "z"))
         (summary (obj-get p "summary"))
         (at (event-at event))
         (direct-p (%direct-spatial-source-p source))
         (existing (sql-row db "SELECT x,z,geom_source,geom_at,dyn_summary,dyn_source,dyn_at,stability FROM spatial_landmarks WHERE place=?1 AND landmark_id=?2 LIMIT 1"
                            place lid)))
    (let* ((new-x (if (realp x) (float x 1d0) (and existing (first existing))))
           (new-z (if (realp z) (float z 1d0) (and existing (second existing))))
           (new-geom-src (if (and (realp x) (realp z)) source (and existing (third existing))))
           (new-geom-at (if (and (realp x) (realp z)) at (and existing (fourth existing))))
           (new-dyn-sum (if (and direct-p (stringp summary) (plusp (length summary)))
                            summary
                            (and existing (fifth existing))))
           (new-dyn-src (if (and direct-p (stringp summary) (plusp (length summary)))
                            source
                            (and existing (sixth existing))))
           (new-dyn-at (if (and direct-p (stringp summary) (plusp (length summary)))
                           at
                           (and existing (seventh existing))))
           (new-stab (if (or (equal stability "dynamic")
                             (and existing (equal (eighth existing) "dynamic")))
                         "dynamic" "static")))
      (sql-exec db "INSERT INTO spatial_landmarks(place,landmark_id,label,kind,stability,x,z,geom_source,geom_at,dyn_summary,dyn_source,dyn_at) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12) ON CONFLICT(place,landmark_id) DO UPDATE SET label=excluded.label,kind=excluded.kind,stability=excluded.stability,x=excluded.x,z=excluded.z,geom_source=excluded.geom_source,geom_at=excluded.geom_at,dyn_summary=excluded.dyn_summary,dyn_source=excluded.dyn_source,dyn_at=excluded.dyn_at"
                place lid label kind new-stab new-x new-z new-geom-src new-geom-at new-dyn-sum new-dyn-src new-dyn-at))))

(define-projection "spatial_map"
  :kind :inline
  :version 1
  :consumes ("spatial.landmark.observed")
  :tables ("CREATE TABLE IF NOT EXISTS spatial_landmarks (place TEXT NOT NULL, landmark_id TEXT NOT NULL, label TEXT NOT NULL, kind TEXT NOT NULL, stability TEXT NOT NULL, x REAL, z REAL, geom_source TEXT, geom_at TEXT, dyn_summary TEXT, dyn_source TEXT, dyn_at TEXT, PRIMARY KEY(place,landmark_id))"
           "CREATE INDEX IF NOT EXISTS spatial_landmarks_dyn_idx ON spatial_landmarks(place,dyn_at)")
  :entity (lambda (e) (obj-get (event-payload e) "place"))
  :reduce #'%reduce-spatial-landmark)

;;; Recording observations (throttled for unchanged static geometry)

(defparameter *spatial-static-refresh-seconds* 3600
  "Do not re-emit unchanged static geometry events more often than this.")

(defun observe-spatial-landmark (kernel &key place landmark-id label (kind "object")
                                             (stability "static") (source "place:map")
                                             fact-class authority
                                             x z summary)
  "Record a first-person landmark observation in PLACE. Static place:map
updates that have not moved (>0.25m) within *spatial-static-refresh-seconds*
are skipped to avoid ledger noise; direct observations always record.
Carries explicit schema fields fact_class and authority (bead v3-u6g.1)."
  (when (and (stringp place) (plusp (length place))
             (stringp landmark-id) (plusp (length landmark-id)))
    (let* ((direct-p (%direct-spatial-source-p source))
           (resolved-class (or (and (stringp fact-class) (plusp (length fact-class)) fact-class)
                               (if (and direct-p (stringp summary) (plusp (length summary)))
                                   "contents"
                                   "geometry")))
           (resolved-auth (or (and (stringp authority) (plusp (length authority)) authority)
                              source))
           (existing (unless direct-p
                       (sql-row (kernel-db kernel)
                                "SELECT x,z,geom_at FROM spatial_landmarks WHERE place=?1 AND landmark_id=?2 LIMIT 1"
                                place landmark-id)))
           (unchanged-p
             (and existing (not direct-p)
                  (realp x) (realp z) (realp (first existing)) (realp (second existing))
                  (< (hypot (- x (first existing)) (- z (second existing))) 0.25d0)
                  (let ((ts (and (stringp (third existing)) (ignore-errors (parse-iso8601 (third existing))))))
                    (and ts (< (- (now) ts) *spatial-static-refresh-seconds*))))))
      (unless unchanged-p
        (append! kernel "spatial.landmark.observed"
                 (obj "place" place
                      "landmark_id" landmark-id
                      "label" (or label landmark-id)
                      "kind" kind
                      "stability" (if (equal stability "dynamic") "dynamic" "static")
                      "source" source
                      "fact_class" resolved-class
                      "authority" resolved-auth
                      "x" (and (realp x) (float x 1d0))
                      "z" (and (realp z) (float z 1d0))
                      "summary" (and (stringp summary) (plusp (length summary))
                                     (subseq summary 0 (min 300 (length summary))))))))))

(defun hypot (dx dz)
  (sqrt (+ (* dx dx) (* dz dz))))

;;; Querying & Ego-centric Orientation

(defun spatial-landmarks-in (kernel place &key (limit 40))
  "All known landmarks in PLACE, as (landmark_id label kind stability x z geom_source geom_at dyn_summary dyn_source dyn_at)."
  (sql-rows (kernel-db kernel)
            "SELECT landmark_id,label,kind,stability,x,z,geom_source,geom_at,dyn_summary,dyn_source,dyn_at FROM spatial_landmarks WHERE place=?1 ORDER BY landmark_id LIMIT ?2"
            place limit))

(defun spatial-known-places (kernel &key (limit 20))
  "Distinct places this agent has mapped."
  (mapcar #'first
          (sql-rows (kernel-db kernel)
                    "SELECT DISTINCT place FROM spatial_landmarks LIMIT ?1"
                    limit)))

(defun %angle-diff-deg (a b)
  "Signed angle difference A - B normalized to (-180, 180]."
  (let ((d (mod (- a b) 360.0d0)))
    (if (> d 180.0d0) (- d 360.0d0) d)))

(defun %ego-sector (sx sz facing-deg tx tz)
  "Classify target (TX, TZ) relative to observer at (SX, SZ) facing FACING-DEG
(0 = north/-z or room convention: atan2(dx, dz) in degrees). Returns
(values sector distance-m) where sector is :in-front :left :right or :behind."
  (let* ((dx (- (float tx 1d0) (float sx 1d0)))
         (dz (- (float tz 1d0) (float sz 1d0)))
         (dist (hypot dx dz)))
    (if (< dist 0.05d0)
        (values :in-front 0.0d0)
        (let* ((bearing (* (/ 180.0d0 pi) (atan dx dz)))
               (rel (%angle-diff-deg bearing (float facing-deg 1d0))))
          (values (cond ((<= (abs rel) 50.0d0) :in-front)
                        ((>= (abs rel) 130.0d0) :behind)
                        ((plusp rel) :left)
                        (t :right))
                  dist)))))

(defun %format-spatial-age (kernel iso)
  (let* ((ts (and (stringp iso) (ignore-errors (parse-iso8601 iso))))
         (stamp (or (and iso (ignore-errors (local-stamp kernel iso))) iso "unknown")))
    (if (null ts)
        stamp
        (let ((secs (max 0 (- (now) ts))))
          (format nil "~a (~a)"
                  stamp
                  (cond ((< secs 120) "just now")
                        ((< secs 7200) (format nil "~dm ago" (round secs 60)))
                        ((< secs 172800) (format nil "~dh ago" (round secs 3600)))
                        (t (format nil "~dd ago" (round secs 86400)))))))))

(defun render-facing-view (kernel place sx sz facing-deg &key people (pose-source "room-state") alt-pose)
  "Render one compact ego-centric orientation line combining mapped landmarks
in PLACE and live PEOPLE ((name x z) ...), with pose provenance and optional
ALT-POSE (list x z facing-deg source) disagreement flagging."
  (let ((in-front '()) (left '()) (right '()) (behind '()))
    (flet ((add-item (label tx tz)
             (when (and (realp tx) (realp tz))
               (multiple-value-bind (sec dist) (%ego-sector sx sz facing-deg tx tz)
                 (let ((entry (cons dist (format nil "~a (~,1fm)" label dist))))
                   (case sec
                     (:in-front (push entry in-front))
                     (:left (push entry left))
                     (:right (push entry right))
                     (:behind (push entry behind))))))))
      (dolist (row (spatial-landmarks-in kernel place :limit 40))
        (add-item (second row) (fifth row) (sixth row)))
      (dolist (p people)
        (destructuring-bind (name px pz) p
          (add-item name px pz))))
    (flet ((fmt (lst)
             (let ((sorted (sort lst #'< :key #'car)))
               (mapcar #'cdr (subseq sorted 0 (min 4 (length sorted)))))))
      (let* ((f-items (fmt in-front))
             (l-items (fmt left))
             (r-items (fmt right))
             (b-items (fmt behind))
             (disagree
               (when (and (listp alt-pose) (>= (length alt-pose) 3)
                          (realp (first alt-pose)) (realp (second alt-pose)) (realp (third alt-pose)))
                 (let ((dp (hypot (- sx (first alt-pose)) (- sz (second alt-pose))))
                       (da (abs (%angle-diff-deg facing-deg (third alt-pose)))))
                   (when (or (> dp 0.5d0) (> da 45.0d0))
                     (format nil "pose_disagreement vs ~a (d=~,1fm, angle=~ddeg)"
                             (or (fourth alt-pose) "local-body") dp (round da))))))
             (parts (remove nil
                            (list (when f-items (format nil "in_front=[~{~a~^, ~}]" f-items))
                                  (when l-items (format nil "left=[~{~a~^, ~}]" l-items))
                                  (when r-items (format nil "right=[~{~a~^, ~}]" r-items))
                                  (when b-items (format nil "behind=[~{~a~^, ~}]" b-items))))))
        (when parts
          (format nil "facing_view (fact_class=geometry+pose, authority=~a, pose=~a~@[; ~a~]): ~{~a~^ | ~}"
                  pose-source pose-source disagree parts))))))

(defun render-place-memory (kernel place &key (limit 6))
  "Render unconditional dated memory markers for dynamic landmarks in PLACE
that this agent has directly observed. Never presents historical observations
as live state."
  (let ((rows (sql-rows (kernel-db kernel)
                        "SELECT landmark_id,label,dyn_summary,dyn_source,dyn_at FROM spatial_landmarks WHERE place=?1 AND dyn_at IS NOT NULL AND dyn_summary IS NOT NULL AND dyn_summary<>'' ORDER BY dyn_at DESC LIMIT ?2"
                        place limit)))
    (when rows
      (format nil "~{~a~^~%~}"
              (loop for (nil label summary source at) in rows
                    collect (format nil "last_seen: ~a at ~a (via ~a, fact_class=contents, authority=~a) — ~a [memory of then, not live now; look to verify]"
                                    label (%format-spatial-age kernel at) (or source "self:look") (or source "self:look") summary))))))

(defun render-place-recall (kernel place)
  "Compact out-of-place spatial memory summary for PLACE (layout + dated
dynamic observations) when recalling a space the agent visited earlier."
  (let ((landmarks (spatial-landmarks-in kernel place :limit 20)))
    (when landmarks
      (let* ((names (mapcar #'second (subseq landmarks 0 (min 10 (length landmarks)))))
             (mem (render-place-memory kernel place :limit 4)))
        (format nil "[Spatial memory of place ~a — layout remembered from earlier visits: ~{~a~^, ~}~@[.~%~a~]]"
                place names mem)))))
