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
┌──────────────────────┬────────────────────────────┬─────────────────────────────────────┐
│ Subsystem            │ Automated Default Behavior │ Manual Escape Hatch                 │
├──────────────────────┼────────────────────────────┼─────────────────────────────────────┤
│ 1. Gamepad Input     │ Global hardware polling    │ Modal Focus / consume()             │
│ 2. Camera Tracking   │ Smooth lerp & bounds clamp │ teleportTo() / setFrozen()          │
│ 3. TileMap Scrolling │ Auto-sync camera to layers │ Parallax ratio / Auto-drift         │
│ 4. Sprite Animation  │ Auto-tick timers & stream  │ Manual pause / time-scale           │
│ 5. Sprite VRAM Alloc │ Buddy Allocator (auto null)│ Manual tile_index (mergen planned)  │
└──────────────────────┴────────────────────────────┴─────────────────────────────────────┘
```

---

## 4. Advanced Game Design Scenarios & Solutions

High-quality 2D action games and RPGs frequently require breaking away from uniform, per-frame updates. Below are the standard advanced gameplay scenarios and how the Zamgba lifecycle architecture natively accommodates them:

### 4.1 Dialogue Boxes & Modal Menus (Input Scoping & Selective Pausing)
* **The Scenario**:
  When a dialogue box or inventory menu opens:
  - Game world actors and physics must pause.
  - UI animations (blinking cursor, talking portrait, scrolling text) must continue ticking.
  - Gamepad inputs (e.g., `A` button) must advance the dialogue without causing the player character underneath to attack or jump.
* **Architectural Solution**:
  1. **Hierarchical Input Scoping (`engine.input.pushScope` / `consume`)**:
     Modals can claim priority over input. When a modal consumes an input event via `engine.input.consume(.A)`, subsequent actor queries in that frame see the button as unpressed.
  2. **Selective Lifecycle Ticking**:
     Game state machines toggle actor ticking (`actors.setPaused(true)`) while leaving UI render and UI animation subsystems running at full 60 Hz:
     ```zig
     if (self.dialogue_box.isOpen()) {
         self.dialogue_box.update(); // Advances typewriter text & cursor
         // Game entities are intentionally not updated
     } else {
         self.player.update();
     }
     ```

### 4.2 Hitstop & Impact Freeze (Decoupled Camera Shake & Actor Freezing)
* **The Scenario**:
  In action games, landing a heavy strike, taking damage, or triggering an explosion requires a brief "hitstop" (freezing the attacker and victim for 3–8 frames) to convey physical weight. However:
  - **Camera Screen Shake must continue to oscillate** during hitstop.
  - Particle effects or damage number popups should continue animating or drifting.
* **Architectural Solution**:
  - The engine decouples **Actor Time Scale** from **Camera & FX Time Scale**.
  - Calling `engine.triggerHitstop(frames)` flags the actor pool to freeze animation and physics integration, while `camera.shake(...)` continues computing its decaying sinusoidal offsets in Stage 3:
  ```zig
  fn onPlayerHitEnemy(player: *Player, enemy: *Enemy) void {
      engine.triggerHitstop(5); // Freezes actor timers for 5 frames
      camera.shake(.{ .magnitude = 4, .duration_frames = 10 }); // Shakes uninterrupted
  }
  ```

### 4.3 Scripted Cutscenes & Dynamic Viewport Boundaries
* **The Scenario**:
  During boss intros or narrative moments:
  - The camera must smoothly detach from the player and pan to focus on a boss or an unlocked door.
  - Upon room transitions (doorways, stairs, or respawning after death), the camera must **instantly snap** to the new coordinates without sweeping across the map.
  - Boss arenas lock the viewport to a single room (240x160), preventing the camera from revealing off-screen level geometry.
* **Architectural Solution**:
  - **Detached Focus Targets**: `camera.target = .entity(&boss)` or `camera.target = .point(door_x, door_y)`.
  - **Instant Snapping (`camera.teleportTo`)**: Clears lerp smoothing history and snaps immediately, preventing 1-frame visual tearing.
  - **Dynamic Viewport Bounds (`camera.limits`)**: Allows updating `min_x`, `max_x`, `min_y`, `max_y` at runtime when entering arena triggers.

### 4.4 Multi-Layer Parallax & Autonomous Background Drifting
* **The Scenario**:
  A platformer often has multiple background layers moving at different rates:
  - **Layer 0 (HUD)**: Priority 0, $0\times$ camera scroll (completely stationary).
  - **Layer 1 (Foreground Props)**: Priority 1, $1.0\times$ camera scroll.
  - **Layer 2 (Far Mountains)**: Priority 2, $0.5\times$ horizontal scroll, $0.2\times$ vertical scroll.
  - **Layer 3 (Distant Sky / Clouds)**: Priority 3, $0.1\times$ camera scroll + an autonomous continuous drift (e.g. 0.5 pixels/frame wind).
* **Architectural Solution**:
  - Each `TileMapLayer` can be configured with an independent parallax configuration:
    ```zig
    bg_sky.setParallax(.{
        .ratio_x = Fixed24_8.fromFloat(0.1),
        .ratio_y = Fixed24_8.zero,
        .auto_scroll_x = Fixed24_8.fromFloat(0.25), // Wind drift
    });
    ```
  - In Stage 3 (Post-Tick), the engine evaluates both camera movement and auto-scroll velocities before writing to `REG_BGxHOFS` and `REG_BGxVOFS`.

### 4.5 Spatial Partitioning & Off-Screen Deactivation (Activation Windows)
* **The Scenario**:
  Large LDtk levels (e.g., $1024 \times 1024$ or $2048 \times 512$ pixels) may contain hundreds of enemies, hazards, and interactive chests.
  - The GBA's 16.78 MHz ARM7TDMI processor cannot simulate physics and animations for 100+ entities every frame within the 16.74 ms frame budget.
  - Entities far outside the screen should enter a "sleeping" state to preserve CPU cycles.
* **Architectural Solution**:
  - The `ActorPool` maintains an **Activation Window** defined as `camera.viewport` expanded by a configurable buffer margin (e.g. 32 pixels in all directions).
  - During Stage 3, only entities inside the activation window run physics integration, animation timer increments, and VRAM DMA streaming.
  - Entities crossing into the activation window fire `onActivate()`; entities leaving fire `onDeactivate()`.

### 4.6 Slow-Motion (Bullet Time) & Asynchronous Time Scales
* **The Scenario**:
  Special gameplay mechanics (dodging bullets in slow motion, witch time, or time-dilation zones) require the game world to run at $0.25\times$ or $0.5\times$ speed, while:
  - The player character moves at $1.0\times$ normal speed.
  - Menus, UI counters, and audio continue at full $1.0\times$ speed.
* **Architectural Solution**:
  - The engine uses fixed-point `Fixed24_8` accumulation for entity animation timers and physics delta times.
  - Global time scale (`engine.setTimeScale(factor)`) sets the default simulation rate.
  - Individual actors or pools can override this via `actor.time_scale_multiplier` (e.g., $2.0\times$ during bullet time).

### 4.7 Fixed-Step Physics Substepping
* **The Scenario**:
  Fast-moving projectiles or precision platforming collision detection can suffer from "tunneling" (passing through 8x8 walls) if updated in a single large step at high velocities.
* **Architectural Solution**:
  - The physics system allows substepping (`kinematics.moveAndCollide` with fixed sub-slices) within Stage 2.
  - The engine pipeline leaves physics integration inside Stage 2 (User Tick), preserving developer control over substep frequency and iterative constraint solving before Stage 3 rendering.

### 4.8 VRAM Tile Allocation: Automated Buddy vs. Manual Tile Planning
* **The Scenario**:
  Managing the 32 KB OBJ VRAM (1024 base 32-byte slots) requires balancing ease-of-use with packing efficiency:
  - Dynamic entities and rapid prototypes benefit from automatic runtime leasing without manual slot tracking.
  - Large games with dense character rosters or massive sprite sets risk running out of tile space if internal fragmentation is unmonitored.
* **Architectural Solution & Best Practices**:
  1. **Automated Default (Buddy Allocator)**:
     - Developers leave `options.tile_index = null`.
     - The engine's zero-heap Buddy allocator dynamically manages power-of-2 ($2^N$) blocks for both `.streaming` and `.static` sprites, handling leasing and lifecycle reclamation upon `deinit()`.
  2. **High-Control Escape Hatch (Manual `tile_index`)**:
     - Developers explicitly specify `options.tile_index = <value>`, bypassing runtime buddy allocation (`vram_alloc = null`).
  3. **Critical Hazard: Never Casually Mix Paradigms**:
     - Mixing automatic Buddy allocation with manual `tile_index` within the same active scene without strict spatial partitioning causes silent tile overwrites and unpredictable visual corruption on hardware.
  4. **Tooling-Driven Verification (`mergen` & Agent Skill)**:
     - Standard developers rely on the Buddy allocator; `mergen vram` and the Agent Skill flag internal fragmentation waste.
     - Advanced developers use `mergen vram` to plan tight, non-overlapping layouts and inject deterministic `tile_index` constants.

---

## 5. Proposed v0.5.0 Developer Experience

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

## 6. Architectural Implementation Plan (v0.5.0)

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
