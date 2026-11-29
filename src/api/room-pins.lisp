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
(defparameter *room-pin-image-max-bytes* (* 4500 1024) "Largest raw image accepted for a bulletin pin (~4.5 MB).")
(defparameter *room-pin-json-max-bytes* (* 6 1024 1024) "Largest JSON upload body accepted by /api/room/pin (6 MB).")

;;; Server-side magic-byte validation and EXIF/GPS/text metadata stripping
;;; (JPEG APP1/APP13/COM, PNG eXIf/tEXt/iTXt/zTXt, WebP EXIF/XMP).

(defun %bytes-match-p (octets offset seq)
  (and (>= (length octets) (+ offset (length seq)))
       (loop for b in seq for i from offset always (= (aref octets i) b))))

(defun %detect-pin-image-mime (octets)
  "Derive MIME strictly from magic bytes (JPEG, PNG, WebP only; no GIF/SVG)."
  (when (typep octets '(simple-array (unsigned-byte 8) (*)))
    (cond
      ((%bytes-match-p octets 0 '(#xff #xd8 #xff)) "image/jpeg")
      ((%bytes-match-p octets 0 '(#x89 #x50 #x4e #x47 #x0d #x0a #x1a #x0a)) "image/png")
      ((and (%bytes-match-p octets 0 '(#x52 #x49 #x46 #x46))
            (%bytes-match-p octets 8 '(#x57 #x45 #x42 #x50))) "image/webp")
      (t nil))))

(defun %u16be (v i) (logior (ash (aref v i) 8) (aref v (1+ i))))
(defun %u32be (v i)
  (logior (ash (aref v i) 24) (ash (aref v (+ i 1)) 16)
          (ash (aref v (+ i 2)) 8) (aref v (+ i 3))))
(defun %u32le (v i)
  (logior (aref v i) (ash (aref v (+ i 1)) 8)
          (ash (aref v (+ i 2)) 16) (ash (aref v (+ i 3)) 24)))

(defun %collect-bytes (chunks)
  (let* ((total (reduce #'+ chunks :key #'length))
         (out (make-array total :element-type '(unsigned-byte 8)))
         (pos 0))
    (dolist (c chunks out)
      (replace out c :start1 pos)
      (incf pos (length c)))))

(defun %strip-jpeg-metadata (octets)
  "Drop JPEG APP1 (EXIF/XMP), APP13 (IPTC), and COM segments; keep scan intact."
  (let ((n (length octets)) (pos 2) (chunks (list (subseq octets 0 2))))
    (loop while (< (+ pos 1) n) do
      (if (/= (aref octets pos) #xff)
          (progn (push (subseq octets pos) chunks) (return))
          (let ((m (aref octets (1+ pos))))
            (cond
              ((= m #xff) (incf pos))
              ((or (= m #xd9) (= m #xda)) ; EOI or SOS (scan data through EOF)
               (push (subseq octets pos) chunks)
               (return))
              ((or (= m #x01) (<= #xd0 m #xd8)) ; standalone markers
               (push (subseq octets pos (+ pos 2)) chunks)
               (incf pos 2))
              ((> (+ pos 4) n)
               (push (subseq octets pos) chunks)
               (return))
              (t
               (let* ((len (%u16be octets (+ pos 2)))
                      (end (min n (+ pos 2 len))))
                 (when (< len 2) (return))
                 (unless (member m '(#xe1 #xed #xfe))
                   (push (subseq octets pos end) chunks))
                 (setf pos end)))))))
    (%collect-bytes (nreverse chunks))))

(defun %strip-png-metadata (octets)
  "Drop PNG eXIf, tEXt, iTXt, and zTXt chunks."
  (let ((n (length octets)) (pos 8) (chunks (list (subseq octets 0 8))))
    (loop while (<= (+ pos 12) n) do
      (let* ((len (%u32be octets pos))
             (end (+ pos 12 len)))
        (when (> end n) (return))
        (let ((ctype (map 'string #'code-char (subseq octets (+ pos 4) (+ pos 8)))))
          (unless (member ctype '("eXIf" "tEXt" "iTXt" "zTXt") :test #'string=)
            (push (subseq octets pos end) chunks)))
        (setf pos end)))
    (%collect-bytes (nreverse chunks))))

(defun %strip-webp-metadata (octets)
  "Drop WebP EXIF and XMP chunks and rewrite the RIFF payload length."
  (let ((n (length octets)) (pos 12) (body '()))
    (loop while (<= (+ pos 8) n) do
      (let* ((len (%u32le octets (+ pos 4)))
             (padded (+ len (mod len 2)))
             (end (+ pos 8 padded)))
        (when (> end n) (return))
        (let ((fourcc (map 'string #'code-char (subseq octets pos (+ pos 4)))))
          (unless (member fourcc '("EXIF" "XMP ") :test #'string=)
            (push (subseq octets pos end) body)))
        (setf pos end)))
    (let* ((payload (%collect-bytes (nreverse body)))
           (riff-size (+ 4 (length payload)))
           (hdr (make-array 12 :element-type '(unsigned-byte 8))))
      (replace hdr octets :end1 12 :end2 12)
      (setf (aref hdr 4) (logand riff-size #xff)
            (aref hdr 5) (logand (ash riff-size -8) #xff)
            (aref hdr 6) (logand (ash riff-size -16) #xff)
            (aref hdr 7) (logand (ash riff-size -24) #xff))
      (%collect-bytes (list hdr payload)))))

(defun %sanitize-pin-image-data-url (raw)
  "Decode RAW data URL, verify JPEG/PNG/WebP magic bytes, strip EXIF/metadata,
and return a clean canonical data URL whose bytes can be hashed and stored."
  (let* ((octets (handler-case (%decode-file-data raw)
                   (error () (%room-refuse "Could not decode image data.")))))
    (when (> (length octets) *room-pin-image-max-bytes*)
      (%room-refuse "That image is larger than ~,1f MB." (/ *room-pin-image-max-bytes* 1048576.0)))
    (let ((mime (%detect-pin-image-mime octets)))
      (unless mime
        (%room-refuse "Only JPEG, PNG, or WebP photos can be pinned to the bulletin board."))
      (let ((clean (cond ((string= mime "image/jpeg") (%strip-jpeg-metadata octets))
                         ((string= mime "image/png") (%strip-png-metadata octets))
                         ((string= mime "image/webp") (%strip-webp-metadata octets))
                         (t octets))))
        (format nil "data:~a;base64,~a" mime (%encode-file-data clean))))))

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
           "CREATE INDEX IF NOT EXISTS room_pins_active_idx ON room_pins(removed_at,at)"
           "CREATE INDEX IF NOT EXISTS room_pins_image_idx ON room_pins(image_id,removed_at)")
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
                     (let ((clean-url (%sanitize-pin-image-data-url image-data)))
                       (handler-case (pai-v3.mind:store-image kernel clean-url)
                         (error (e) (%room-refuse "~a" e))))))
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
  "Present operator (any pin) or original author removes PIN-ID from the board,
pruning its blob if no other active pin still references that image_id."
  (unless (room-present-p kernel member)
    (%room-refuse "You can unpin items only while you are in ~a." (setting kernel "room.name")))
  (let ((row (sql-row (kernel-db kernel)
                      "SELECT author,caption,image_id FROM room_pins WHERE pin_id=?1 AND removed_at IS NULL LIMIT 1"
                      pin-id)))
    (unless row (%room-refuse "There is no pin ~a on the board." pin-id))
    (unless (or (equal member +room-operator+) (equal member (first row)))
      (%room-refuse "Only the operator or the person who pinned it can take down ~a." pin-id))
    (append! kernel "room.pin.removed" (obj "pin_id" pin-id "by" member))
    (let ((img-id (third row)))
      (when (and (stringp img-id) (plusp (length img-id))
                 (null (sql-value (kernel-db kernel)
                                  "SELECT 1 FROM room_pins WHERE image_id=?1 AND removed_at IS NULL LIMIT 1"
                                  img-id)))
        (ignore-errors (sql-exec (pai-v3.mind::%image-db kernel) "DELETE FROM images WHERE id=?1" img-id))))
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
