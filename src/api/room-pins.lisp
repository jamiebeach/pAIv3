(in-package #:pai-v3.api)

;;; The Shared Room Bulletin Board (visual 3D corkboard for photos & cards).
;;;
;;; - Small ledger events only (I9): room.pin.added and room.pin.removed store
;;;   metadata and content-addressed image_id; image bytes live in the room's
;;;   existing blob store via pai-v3.mind:store-image / image-row.
;;; - Inline projection "room_pins" (:version 1) consumes only these two new
;;;   event types so existing room/agent stores stay ready with zero rebuilds.
;;; - Up to 12 active pins (slots 0..11, 4x3 corkboard grid).
;;; - Passive in room-state: metadata only, never auto-wakes agents; full text
;;;   and photo bytes are pulled on demand via examine_pin or /api/room/pin-image.

(defparameter *room-pins-most* 12 "Active pins that fit on the 4x3 cork bulletin board.")
(defparameter *room-pin-caption-most* 200 "Longest pin caption, in characters.")
(defparameter *room-pin-text-most* 1000 "Longest optional pin body text, in characters.")

(define-event-type "room.pin.added"
  :schema (("pin_id" :string) ("author" :string) ("name" :string) ("kind" :string)
           ("caption" :string) ("text" :string :optional) ("image_id" :string :optional)
           ("slot" :integer)))

(define-event-type "room.pin.removed"
  :schema (("pin_id" :string) ("by" :string)))

(define-projection "room_pins"
  :kind :inline
  :version 1
  :consumes ("room.pin.added" "room.pin.removed")
  :tables ("CREATE TABLE IF NOT EXISTS room_pins (pin_id TEXT PRIMARY KEY, author TEXT NOT NULL, name TEXT NOT NULL, kind TEXT NOT NULL, caption TEXT NOT NULL, text TEXT, image_id TEXT, slot INTEGER NOT NULL, at TEXT NOT NULL, removed_at TEXT, removed_by TEXT)"
           "CREATE INDEX IF NOT EXISTS room_pins_active_idx ON room_pins(removed_at,at)")
  :entity (lambda (e) (obj-get (event-payload e) "pin_id"))
  :reduce
  (lambda (db e)
    (let ((p (event-payload e)) (type (event-type e)) (at (event-at e)))
      (flet ((f (k) (%given (obj-get p k))))
        (cond
          ((string= type "room.pin.added")
           (sql-exec db "INSERT OR IGNORE INTO room_pins(pin_id,author,name,kind,caption,text,image_id,slot,at) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9)"
                     (f "pin_id") (f "author") (f "name") (or (f "kind") "note")
                     (f "caption") (f "text") (f "image_id") (or (f "slot") 0) at))
          ((string= type "room.pin.removed")
           (sql-exec db "UPDATE room_pins SET removed_at=?2,removed_by=?3 WHERE pin_id=?1 AND removed_at IS NULL"
                     (f "pin_id") at (f "by"))))))))

(defun room-pins (kernel)
  "Active bulletin board pins (metadata only, newest first). Never includes body text or image bytes."
  (loop for (id author name kind caption img slot at) in
           (sql-rows (kernel-db kernel)
                     "SELECT pin_id,author,name,kind,caption,image_id,slot,at FROM room_pins WHERE removed_at IS NULL ORDER BY at DESC LIMIT ?1"
                     *room-pins-most*)
        collect (obj "pin_id" id "author" author "name" name "kind" kind
                     "caption" caption "has_image" (if (and (stringp img) (plusp (length img))) t :false)
                     "slot" slot "at" at)))

(defun %next-free-pin-slot (kernel)
  "Lowest unused corkboard slot 0..11, or NIL when the board is full."
  (let ((used (mapcar #'first
                      (sql-rows (kernel-db kernel)
                                "SELECT slot FROM room_pins WHERE removed_at IS NULL ORDER BY at DESC LIMIT ?1"
                                *room-pins-most*))))
    (loop for s from 0 below *room-pins-most*
          unless (member s used) return s)))

(defun room-add-pin (kernel member &key caption text image-data)
  "MEMBER, present, pins a photo or card onto the shared room bulletin board."
  (unless (room-present-p kernel member)
    (%room-refuse "You can pin to the bulletin board only while you are in ~a." (setting kernel "room.name")))
  (let* ((cap (string-trim '(#\Space #\Tab #\Newline #\Return) (if (stringp caption) caption "")))
         (body (let ((s (string-trim '(#\Space #\Tab #\Newline #\Return) (if (stringp text) text ""))))
                 (and (plusp (length s)) s)))
         (has-img (and (stringp image-data) (plusp (length (string-trim " " image-data)))))
         (slot (%next-free-pin-slot kernel)))
    (when (zerop (length cap))
      (%room-refuse "Add a short caption for what you are pinning."))
    (when (> (length cap) *room-pin-caption-most*)
      (%room-refuse "Keep the caption under ~d characters." *room-pin-caption-most*))
    (when (and body (> (length body) *room-pin-text-most*))
      (%room-refuse "Keep the pin text under ~d characters." *room-pin-text-most*))
    (unless slot
      (%room-refuse "The bulletin board is full (~d pins). Unpin one first." *room-pins-most*))
    (let* ((img-id (when has-img
                     (handler-case (pai-v3.mind:store-image kernel image-data)
                       (error (e) (%room-refuse "~a" e)))))
           (kind (if img-id "photo" "note"))
           (id (format nil "p-~(~a~)" (subseq (ironclad:byte-array-to-hex-string (ironclad:random-data 6)) 0 11)))
           (name (%room-member-name kernel member))
           (payload (obj "pin_id" id "author" member "name" name "kind" kind
                         "caption" cap "slot" slot)))
      (when body (setf (gethash "text" payload) body))
      (when img-id (setf (gethash "image_id" payload) img-id))
      (append! kernel "room.pin.added" payload)
      (when (fboundp 'broadcast)
        (ignore-errors
          (funcall 'broadcast "room" (obj "kind" "pinned" "pin_id" id "name" name
                                          "caption" cap "at" (now-iso8601)))))
      (obj "status" "pinned" "pin_id" id "kind" kind "slot" slot))))

(defun room-remove-pin (kernel member pin-id)
  "Present operator (any pin) or original author removes PIN-ID from the board."
  (unless (room-present-p kernel member)
    (%room-refuse "You can unpin items only while you are in ~a." (setting kernel "room.name")))
  (let ((row (sql-row (kernel-db kernel)
                      "SELECT author,caption FROM room_pins WHERE pin_id=?1 AND removed_at IS NULL LIMIT 1"
                      pin-id)))
    (unless row (%room-refuse "There is no pin ~a on the board." pin-id))
    (unless (or (equal member +room-operator+) (equal member (first row)))
      (%room-refuse "Only the operator or the person who pinned it can take down ~a." pin-id))
    (append! kernel "room.pin.removed" (obj "pin_id" pin-id "by" member))
    (when (fboundp 'broadcast)
      (ignore-errors
        (funcall 'broadcast "room" (obj "kind" "unpinned" "pin_id" pin-id
                                        "name" (%room-member-name kernel member)
                                        "at" (now-iso8601)))))
    (obj "status" "unpinned" "pin_id" pin-id)))

(defun room-examine-pin (kernel member pin-id &key (include-image t))
  "MEMBER, present, examines PIN-ID (caption, full text, and optional photo data URL)."
  (unless (room-present-p kernel member)
    (%room-refuse "You can examine the bulletin board only while you are in ~a." (setting kernel "room.name")))
  (let ((row (sql-row (kernel-db kernel)
                      "SELECT author,name,kind,caption,text,image_id,slot,at FROM room_pins WHERE pin_id=?1 AND removed_at IS NULL LIMIT 1"
                      pin-id)))
    (unless row (%room-refuse "There is no pin ~a on the board." pin-id))
    (destructuring-bind (author name kind caption text img-id slot at) row
      (let* ((data-url (and include-image (stringp img-id) (plusp (length img-id))
                            (pai-v3.mind:image-data-url kernel img-id)))
             (res (obj "pin_id" pin-id "author" author "from" name "kind" kind
                       "caption" caption "slot" slot "at" at
                       "has_image" (if (and (stringp img-id) (plusp (length img-id))) t :false))))
        (when (and (stringp text) (plusp (length text)))
          (setf (gethash "text" res) text))
        (when (stringp data-url)
          (setf (gethash "image_data" res) data-url))
        res))))

(defun room-pin-image-bytes (kernel pin-id)
  "Return (values octets mime) for active PIN-ID's photo, or (values nil nil)."
  (let ((img-id (sql-value (kernel-db kernel)
                           "SELECT image_id FROM room_pins WHERE pin_id=?1 AND removed_at IS NULL LIMIT 1"
                           pin-id)))
    (when (and (stringp img-id) (plusp (length img-id)))
      (let ((row (pai-v3.mind:image-row kernel img-id)))
        (when row (values (second row) (first row)))))))
