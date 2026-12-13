# Engine Lifecycle & Automated Frame Pipeline Architecture

This document details the architectural design, stage execution ordering, automated subsystems, and manual override mechanisms for the Zamgba engine lifecycle (`engine.run`).

---

## 1. Motivation & Problem Statement

In previous versions of Zamgba (v0.1.0 – v0.4.0), the client application's `tick()` method bore the responsibility of manually orchestrating several per-frame engine subsystems:
```zig
pub fn tick(self: *@This()) void {
    // 1. Manually poll gamepad hardware registers
    self.input.update();

    // 2. Game logic & player motion
    // ...

    // 3. Manually update camera target tracking & lerp smoothing
    self.camera.follow(self.player.sprite.aabb);
    self.camera.update(); // Easily forgotten!

    // 4. Manually sync camera scroll offsets into TileMap hardware registers
    self.camera.applyToTileMap(&self.bg_layer);
    engine.setCamera(&self.camera);

    // 5. Manually update animated sprite timers & frame streaming
    self.player.update();

    // 6. Stage sprites into shadow OAM
    engine.drawSprite(&self.player);
}
```

This manual approach introduces several hazards and ergonomics issues:
1. **Silent Bugs via Forgotten Steps**: If a developer forgets `camera.update()`, the camera tracking becomes unresponsive or jittery.
2. **Execution Order Sensitivity**: Calling `applyToTileMap()` before `camera.update()` syncs stale viewport coordinates from the previous frame.
3. **Boilerplate Duplication**: Every game and demo must repeat identical polling and register-syncing boilerplate.

The v0.5.0 engine architecture solves this through an **Automated Frame Pipeline** within `engine.run()`, adhering to the design principle:
> **"Default to Convenience, Escape to Control."**

---

## 2. The Automated Frame Pipeline

The engine loop strictly divides every 16.74 ms (60 Hz) frame into five deterministic stages:

```
┌────────────────────────────────────────────────────────────────────────┐
│                          1 Frame (16.74 ms)                            │
├──────────────┬──────────────┬──────────────┬─────────────┬─────────────┤
│ Stage 1:     │ Stage 2:     │ Stage 3:     │ Stage 4:    │ Stage 5:    │
│ Pre-Tick     │ User Tick    │ Post-Tick    │ VBlank Wait │ VBlank DMA  │
│ (Engine Auto)│ (Game Logic) │ (Engine Auto)│ & IntrWait  │ & OAM Sync  │
└──────────────┴──────────────┴──────────────┴─────────────┴─────────────┘
```

### Stage 1: Pre-Tick (Engine-Automated)
* **Global Gamepad Polling**: Reads `REG_KEYINPUT`, updates button transitions, and calculates `isJustPressed` / `isJustReleased` edges.
* **Frame Counter & Delta Time**: Increments the internal engine tick counter.
* **Shadow Buffer Reset**: Clears shadow OAM sprite count (`sprite_count = 0`).

### Stage 2: User Tick (`game.tick()`)
* **Pure Game Logic**: Developers query `engine.input.isPressed(.A)` or `engine.input.isJustPressed(.Start)`.
* **Entity Kinematics & Physics**: Velocity integration, collision queries (`moveAndCollide`).
* **Sprite Submission**: Submitting world-space sprites (`engine.drawSprite`) and screen-space UI elements (`engine.drawUi`).

### Stage 3: Post-Tick (Engine-Automated)
* **Camera Lerp & Bounds Clamping**: If an active camera is registered (`engine.registerCamera(&cam)`), its `update()` method executes automatically.
* **Automated TileMap Viewport Sync**: The active camera automatically uploads horizontal/vertical scroll offsets to all registered `TileMapLayer` instances.
* **Actor & Animation Progression**: If an `ActorPool` is registered, active sprite animations advance their internal frame timers.

### Stage 4: VBlank Wait (`SWI IntrWait`)
* Suspends CPU execution into low-power halt mode until the VBlank hardware interrupt fires, guaranteeing zero screen tearing.

### Stage 5: VBlank DMA & Hardware Commit
* Flushes pending tile data via `DmaQueue`.
* Copies shadow OAM (128 entries, 1024 bytes) to hardware OAM via 32-bit DMA3.
* Writes hardware scroll registers (`REG_BGxHOFS`, `REG_BGxVOFS`).

---

## 3. Automated Subsystems & Manual Escape Hatches

Complete automation must never preclude specialized game design requirements. The engine provides explicit escape hatches for every automated subsystem:

```
┌──────────────────────┬────────────────────────────┬─────────────────────────────┐
│ Subsystem            │ Automated Default Behavior │ Manual Escape Hatch         │
├──────────────────────┼────────────────────────────┼─────────────────────────────┤
│ 1. Gamepad Input     │ Global hardware polling    │ Modal Focus / consume()     │
│ 2. Camera Tracking   │ Smooth lerp & bounds clamp │ teleportTo() / setFrozen()  │
│ 3. TileMap Scrolling │ Auto-sync camera to layers │ Manual Parallax Callback    │
│ 4. Sprite Animation  │ Auto-tick timers & stream  │ Manual pause / time-scale   │
└──────────────────────┴────────────────────────────┴─────────────────────────────┘
```

### 3.1 Gamepad Input: Modal Focus & Consumption
* **Default**: `engine.input` polls all keys on every frame.
* **Escape Hatch (UI Modal / Dialogue)**:
  - When a dialogue box or pause menu opens, gameplay entities should not react to D-Pad or Action buttons.
  - The UI layer calls `engine.input.consume(key)` or pushes an `InputScope`, preventing world actors from processing the input during that frame:
  ```zig
  if (dialogue.isActive()) {
      if (engine.input.isJustPressed(.A)) {
          dialogue.advance();
          engine.input.consume(.A); // Gameplay entities will see A as unpressed
      }
  }
  ```

### 3.2 Camera Tracking: Instant Teleportation & Cutscene Freezing
* **Default**: Camera smoothly interpolates toward its target using `smooth_speed`.
* **Escape Hatch (Teleport / Respawn / Cutscenes)**:
  - Smooth lerp causes undesirable sweeping motion when a player respawns, enters a door, or warps across the map.
  - Calling `camera.teleportTo(x, y)` instantly snaps the camera position and clears velocity/lerp history.
  - Calling `camera.setFrozen(true)` locks camera scroll during boss intros, screen wipes, or room-locked arena encounters.

### 3.3 TileMap Scrolling: Parallax Layers
* **Default**: Every registered layer mirrors camera scroll 1:1.
* **Escape Hatch (Multi-Layer Parallax)**:
  - Background layers representing distant clouds, mountains, or skies scroll at fractional rates (e.g., $0.25\times$ or $0.5\times$).
  - Layers can be registered with a parallax factor (`layer.setParallaxRatio(0.25, 0.0)`), allowing the post-tick pipeline to calculate the correct sub-register offsets automatically.

### 3.4 Animation & Time Dilation: Hitstop & Pause
* **Default**: All sprites tick their animation timers forward at 60 Hz.
* **Escape Hatch (Hitstop / Slow-Motion)**:
  - Combat impacts require freezing action for 3–6 frames (hitstop).
  - Calling `engine.setGlobalTimeScale(0)` pauses animation progression while allowing UI and menu animations to continue ticking.

---

## 4. Proposed v0.5.0 Developer Experience

With the automated pipeline implemented in v0.5.0, the developer's per-frame `tick()` simplifies down to purely domain-specific gameplay:

```zig
pub fn tick(self: *@This()) void {
    // 1. Move player directly using engine input
    const speed: i32 = 2;
    if (engine.input.isPressed(.Left))  self.player.moveBy(-speed, 0);
    if (engine.input.isPressed(.Right)) self.player.moveBy(speed, 0);
    if (engine.input.isPressed(.Up))    self.player.moveBy(0, -speed);
    if (engine.input.isPressed(.Down))  self.player.moveBy(0, speed);

    // 2. Camera automatically tracks player target
    self.camera.target = self.player.aabb;

    // 3. Submit sprites (camera update, register sync, and animation ticks are handled by engine)
    engine.drawSprite(&self.player);
    for (&self.hud_hearts) |*heart| {
        engine.drawUi(engine.uiSprite(heart));
    }
}
```

---

## 5. Architectural Implementation Plan (v0.5.0)

1. **Phase 1: Input Engine Refactor**
   - Integrate `InputState` directly into `zamgba.engine` with automatic pre-tick polling.
   - Implement `isJustPressed(key)` and `isJustReleased(key)` edge detection via XOR difference between current and previous frame bitmasks.
   - Provide `engine.input.consume(key)` API.
2. **Phase 2: Camera & TileMap Auto-Sync**
   - Extend `engine.registerCamera(*Camera2D)` and `engine.registerTileMap(*TileMapLayer)`.
   - Implement post-tick camera resolution and hardware register commit inside `engine.run()`.
3. **Phase 3: Actor Lifecycle Pool (`ActorPool`)**
   - Provide contiguous fixed-capacity entity storage.
   - Automatic iteration for physics bounding box updates, animation ticking, and frustum-culled rendering.
