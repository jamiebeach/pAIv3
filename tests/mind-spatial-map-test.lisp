(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)

;;; Generic first-person semantic spatial map tests (bead v3-u6g).

(deftest single-declared-authority-keeps-direct-dynamic-summary-safe-from-place-map
  (with-temp-kernel (k :agent-id "spatial-auth-test")
    ;; 1. place:map records static geometry (and attempts a coarse summary that must be ignored).
    (observe-spatial-landmark k :place "studio" :landmark-id "bulletin_board"
                                :label "bulletin_board" :kind "board"
                                :stability "dynamic" :source "place:map"
                                :x 0.0d0 :z -2.0d0 :summary "coarse map guess")
    (let ((row (first (spatial-landmarks-in k "studio"))))
      (is (equal "bulletin_board" (first row)))
      (is (= -2.0d0 (sixth row)) "geometry stored from place:map")
      (is (stringp (eighth row)) "static geometry carries geom_at timestamp")
      (is (null (ninth row)) "coarse place:map never writes dynamic summary"))
    ;; 2. Direct self:look records authoritative dynamic summary.
    (observe-spatial-landmark k :place "studio" :landmark-id "bulletin_board"
                                :label "bulletin_board" :kind "board"
                                :stability "dynamic" :source "self:look"
                                :summary "3 pins: weather note, sketch, tea schedule")
    ;; 3. A subsequent place:map update moves geometry slightly but NEVER overwrites dyn_summary.
    (observe-spatial-landmark k :place "studio" :landmark-id "bulletin_board"
                                :label "bulletin_board" :kind "board"
                                :stability "dynamic" :source "place:map"
                                :x 0.5d0 :z -2.0d0 :summary "should be ignored")
    (let ((row (first (spatial-landmarks-in k "studio"))))
      (is (= 0.5d0 (fifth row)) "geometry updated")
      (is (search "3 pins: weather note" (ninth row)) "direct self:look summary preserved")
      (is (equal "self:look" (tenth row)) "source stays self:look"))))

(deftest ego-centric-facing-view-includes-landmarks-people-and-pose-disagreement
  (with-temp-kernel (k :agent-id "spatial-view-test")
    ;; Observer at (0,0) facing 0 deg (+z).
    (observe-spatial-landmark k :place "lab" :landmark-id "window" :label "window"
                                :kind "furniture" :stability "static" :source "place:map"
                                :x 0.0d0 :z 3.0d0)
    (observe-spatial-landmark k :place "lab" :landmark-id "board" :label "bulletin_board"
                                :kind "board" :stability "dynamic" :source "place:map"
                                :x 0.0d0 :z -1.0d0)
    (observe-spatial-landmark k :place "lab" :landmark-id "desk" :label "worktable"
                                :kind "furniture" :stability "static" :source "place:map"
                                :x 2.0d0 :z 0.0d0)
    (let ((view (render-facing-view k "lab" 0.0d0 0.0d0 0.0d0
                                    :people (list (list "Nova" 1.5d0 0.0d0))
                                    :pose-source "room-state"
                                    :alt-pose (list 0.0d0 0.0d0 180.0d0 "local-body"))))
      (is (search "pose=room-state" view) "declares pose provenance")
      (is (search "pose_disagreement vs local-body" view) "flags 180-deg pose disagreement")
      (is (search "in_front=[window (3.0m)]" view) "classifies front landmark")
      (is (search "behind=[bulletin_board (1.0m)]" view) "classifies behind landmark")
      (is (search "Nova (1.5m)" view) "includes present people alongside furniture")
      (is (search "worktable (2.0m)" view) "includes side landmark"))))

(deftest dynamic-memory-and-out-of-place-recall-carry-unconditional-dated-markers
  (with-temp-kernel (k :agent-id "spatial-recall-test")
    (observe-spatial-landmark k :place "workshop" :landmark-id "bench" :label "workbench"
                                :kind "furniture" :stability "static" :source "place:map"
                                :x 1.0d0 :z 1.0d0)
    (observe-spatial-landmark k :place "workshop" :landmark-id "board" :label "tool_board"
                                :kind "board" :stability "dynamic" :source "self:look"
                                :summary "2 wrenches and a caliper")
    (let ((mem (render-place-memory k "workshop"))
          (rec (render-place-recall k "workshop")))
      (is (search "last_seen: tool_board" mem))
      (is (search "2 wrenches and a caliper" mem))
      (is (search "[memory of then, not live now; look to verify]" mem)
          "dynamic observations unconditionally carry memory-of-then marker")
      (is (search "Spatial memory of place workshop" rec))
      (is (search "workbench" rec) "out-of-place recall includes mapped layout")
      (is (search "2 wrenches and a caliper" rec) "out-of-place recall includes dated dynamic observation"))))

(run-suite "mind-spatial-map")
