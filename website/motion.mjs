// Spring physics + 60 fps motion engine for the website's live Pip. This section (from the first comment to the end of createMotionEngine) is a
// byte-for-byte copy of desktop/pip-ui.mjs so the product site shows the real thing while staying standalone (no imports from outside website/).
// website/test/motion.test.mjs fails if the copy drifts from desktop/pip-ui.mjs.

/* ---------------------------------------------------------------------------------------------
 * Spring physics after WWDC23 "Animate with springs" (session 10158).
 * Springs are parameterized by perceptual duration + bounce (Apple's conversion, mass = 1):
 *   stiffness = (2*pi / duration)^2
 *   damping   = (1 - bounce) * 4*pi / duration            (bounce >= 0)
 *   damping   = 4*pi / (duration * (1 + bounce))          (bounce < 0)
 * Presets: smooth (bounce 0), snappy (bounce ~0.15), bouncy (bounce ~0.3).
 * The solver integrates position + velocity, so retargeting mid-flight keeps the current velocity
 * (interruptible), and settling is a gradual tail instead of a hard stop.
 * ------------------------------------------------------------------------------------------- */
export const SPRING = Object.freeze({
  smooth: { duration: 0.5, bounce: 0 },
  snappy: { duration: 0.4, bounce: 0.15 },
  bouncy: { duration: 0.55, bounce: 0.3 },
});

export function springParams(duration, bounce) {
  const stiffness = (2 * Math.PI / duration) ** 2;
  const damping = bounce >= 0 ? ((1 - bounce) * 4 * Math.PI) / duration : (4 * Math.PI) / (duration * (1 + bounce));
  return { mass: 1, stiffness, damping };
}

/** One scalar damped spring: x, v integrated with fixed sub-steps. */
export function createSpring(preset, x = 0) {
  const { stiffness: k, damping: c } = springParams(preset.duration, preset.bounce);
  return { x, v: 0, target: x, k, c };
}
export function stepSpring(sp, dt) {
  const steps = Math.max(1, Math.ceil(dt / 0.004));
  const h = dt / steps;
  for (let i = 0; i < steps; i++) {
    const a = -sp.k * (sp.x - sp.target) - sp.c * sp.v;
    sp.v += a * h;
    sp.x += sp.v * h;
  }
  return sp;
}
const springSettled = (sp, eps, veps) => Math.abs(sp.x - sp.target) < eps && Math.abs(sp.v) < veps;


/* ---------------------------------------------------------------------------------------------
 * Unified motion loop (WWDC23 10158 springs): ONE requestAnimationFrame loop drives the salto
 * springs, the procedural state motion (head turns, tilts, bobs, wiggles, ear motion) and the
 * cursor eye-tracking. Every layer is written once per frame as an inline transform, so nothing
 * fights a CSS transition or keyframe. State changes only move spring targets/amplitudes, so
 * switching states or bouncing during the salto blends with continuous position and velocity.
 * ------------------------------------------------------------------------------------------- */
export function createMotionEngine({ win, doc, dock, row, mascot, controller, restOnSleep = false }) {
  const body = mascot.querySelector(".pip-body");
  const face = mascot.querySelector(".pip-face");
  const earL = mascot.querySelector(".ear.l");
  const earR = mascot.querySelector(".ear.r");
  const eyes = [...mascot.querySelectorAll(".eye")];
  const canRun = typeof win.requestAnimationFrame === "function" && mascot.style && typeof mascot.style.setProperty === "function" && body && face;
  const reduced = () => Boolean(win.matchMedia && win.matchMedia("(prefers-reduced-motion: reduce)").matches);
  const now = () => (win.performance && win.performance.now ? win.performance.now() : Date.now());

  // springs
  const sy = createSpring({ duration: 0.66, bounce: 0.32 });    // salto vertical (bouncy landing)
  const srot = createSpring({ duration: 0.68, bounce: 0.08 });   // salto spin (~0.7 s, easy to follow)
  const tilt = createSpring(SPRING.snappy);                      // head tilt (deg)
  const bob = createSpring(SPRING.smooth);                       // vertical bob (px)
  const sway = createSpring(SPRING.smooth);                      // horizontal sway (px)
  const ex = createSpring({ duration: 0.16, bounce: 0 });        // eye tracking x
  const ey = createSpring({ duration: 0.16, bounce: 0 });        // eye tracking y
  const amp = {};                                                // per-state blend weights 0..1
  const ampSpring = (k) => (amp[k] ||= createSpring({ duration: 0.45, bounce: 0 }));
  const earPerk = createSpring(SPRING.bouncy);
  // accessories: Lupe / Brille fly off or spring up from below (interruptible springs)
  const lupeEl = mascot.querySelector(".acc.lupe");
  const brilleEl = mascot.querySelector(".acc.brille");
  const mkAcc = (elm, dir) => ({ elm, dir, on: false, delay: 0, wasVisible: false,
    x: createSpring({ duration: 0.36, bounce: 0 }), y: createSpring({ duration: 0.36, bounce: 0 }),
    r: createSpring({ duration: 0.36, bounce: 0 }), s: createSpring({ duration: 0.36, bounce: 0 }), o: createSpring({ duration: 0.3, bounce: 0 }) });
  const accs = [mkAcc(lupeEl, 1), mkAcc(brilleEl, -1)];
  const setAcc = (a, preset) => { for (const k of ["x", "y", "r", "s"]) setSpring(a[k], preset.duration, preset.bounce); };
  for (const a of accs) { a.y.x = 26; a.s.x = 0.65; a.o.x = 0; }

  let rafId = 0, last = 0, t0 = now(), dead = false, saltoActive = false;
  let descend = false; // going down (Watch OFF / hidden): slow critically damped sink driven by sy
  const SINK_Y = 76;
  const op = createSpring({ duration: 0.8, bounce: 0 });
  const setSpring = (sp, duration, bounce) => { const { stiffness, damping } = springParams(duration, bounce); sp.k = stiffness; sp.c = damping; };
  const SALTO_Y = { duration: 0.66, bounce: 0.32 };
  // restOnSleep (inline mascots on pages, not the bottom-edge dock): "sleeping" is a visible doze (drooped ears, closed eyes) instead of sinking out of sight.
  const isDown = () => { const m = dock.dataset.mascot; return (!restOnSleep && (!controller.getState().watching || m === "sleeping")) || m === "hidden" || m === "sinking"; };
  let ptr = null, ptrAt = -1e9, hover = false;
  let anchor = null, anchorDirty = true;

  const invalidate = () => { anchorDirty = true; wake(); };
  /** Resting centre of Pip, measured from the non-moving .pip-row (never from the bouncing mascot). */
  function anchorCenter() {
    if (!anchorDirty && anchor) return anchor;
    if (!row.getBoundingClientRect || !mascot.offsetWidth) return null;
    const rr = row.getBoundingClientRect();
    const scale = row.offsetWidth ? rr.width / row.offsetWidth : 1;
    anchor = {
      x: rr.left + (mascot.offsetLeft + mascot.offsetWidth / 2) * scale,
      y: rr.top + (mascot.offsetTop + mascot.offsetHeight / 2) * scale,
    };
    anchorDirty = false;
    return anchor;
  }

  const visible = () => !isDown() || saltoActive || descend || Math.abs(sy.x) > 0.4 || Math.abs(sy.target - sy.x) > 0.4
    || Math.abs(op.x - op.target) > 0.01 || accs.some((a) => Math.abs(a.o.x - a.o.target) > 0.01 || a.delay > 0);

  function frame(t) {
    rafId = 0;
    if (dead) return;
    const dt = Math.min(0.033, Math.max(0.001, (t - last) / 1000 || 0.016));
    last = t;
    const time = (t - t0) / 1000;
    const state = dock.dataset.mascot || "hidden";

    // --- state blend weights (spring toward 1 for the active state, 0 otherwise) ---
    const keys = ["idle", "peek", "asking", "working", "done", "sleeping"];
    let w = {};
    for (const k of keys) { const sp = ampSpring(k); sp.target = state === k ? 1 : 0; stepSpring(sp, dt); w[k] = Math.max(0, sp.x); }

    // --- procedural state motion (continuous sin), blended by weights ---
    let tiltT = 0, bobT = 0, swayT = 0, faceT = 0, earLT = 0, earRT = 0;
    // idle: curious head-turn cycle + glances
    tiltT += w.idle * (1.6 * Math.sin(time * 0.98) + 0.8 * Math.sin(time * 2.3));
    faceT += w.idle * 1.4 * Math.sin(time * 0.98);
    earLT += w.idle * 2.5 * Math.sin(time * 0.98 + 0.6);
    earRT += w.idle * -2.0 * Math.sin(time * 0.8);
    bobT += w.idle * 0.5 * Math.sin(time * 1.9);                  // breathing
    // sleeping (only visible with restOnSleep): slow breathing, ears drooped
    tiltT += w.sleeping * 2.5 * Math.sin(time * 0.6);
    bobT += w.sleeping * (1.4 + 0.9 * Math.sin(time * 1.2));
    earLT += w.sleeping * -24; earRT += w.sleeping * 24;
    // offer: German Shepherd curious head tilt
    tiltT += w.peek * (-4 + 7 * Math.sin(time * 1.75));
    bobT += w.peek * -1 + w.peek * -0.6 * Math.sin(time * 3.5);
    faceT += w.peek * (-1.2 + 2.4 * Math.sin(time * 1.75));
    earLT += w.peek * (-6 + 4 * Math.sin(time * 3.5));
    earRT += w.peek * (6 + 4 * Math.sin(time * 3.5 + 0.4));
    // asking
    tiltT += w.asking * (4 + 6 * Math.sin(time * 1.96));
    faceT += w.asking * 1.8 * Math.sin(time * 1.96);
    earRT += w.asking * (8 + 3 * Math.sin(time * 2.8));
    // working: focus wiggle + scanning
    tiltT += w.working * 5 * Math.sin(time * 7.0);
    bobT += w.working * -1.0 * (0.5 + 0.5 * Math.sin(time * 14));
    faceT += w.working * 3.0 * Math.sin(time * 3.5);
    earLT += w.working * 4.5 * Math.sin(time * 7.0 + 1.2);
    earRT += w.working * 4.5 * Math.sin(time * 7.0 - 1.2);
    // done: happy wiggle
    tiltT += w.done * 4 * Math.sin(time * 3.9);
    bobT += w.done * -1.2 * Math.abs(Math.sin(time * 3.9));
    earLT += w.done * -7 * Math.sin(time * 3.9);
    earRT += w.done * 7 * Math.sin(time * 3.9);
    // hover perk
    earPerk.target = hover ? 1 : 0; stepSpring(earPerk, dt);
    earLT += -6 * earPerk.x; earRT += 6 * earPerk.x;

    tilt.target = tiltT; bob.target = bobT; sway.target = swayT;
    stepSpring(tilt, dt); stepSpring(bob, dt); stepSpring(sway, dt);

    // --- going down: slow smooth sink below the edge (unless a salto is running) ---
    if (!saltoActive) {
      if (isDown() && !descend && sy.target !== SINK_Y) { descend = true; setSpring(sy, 0.8, 0); sy.target = SINK_Y; }
      if (descend && Math.abs(sy.x - SINK_Y) < 0.3 && Math.abs(sy.v) < 3) descend = false;
      // visible again without a Watch toggle (e.g. hidden -> offer): rise back smoothly, keeping velocity
      if (!isDown() && sy.target === SINK_Y) { descend = false; setSpring(sy, 0.5, 0.18); sy.target = 0; }
    }

    // --- salto springs ---
    stepSpring(sy, dt); stepSpring(srot, dt);
    if (saltoActive && springSettled(sy, 0.15, 2) && springSettled(srot, 0.1, 2)) {
      saltoActive = false;
      mascot.classList.remove("pip-salto");
    }
    // while spinning, damp the body motion so the flip reads cleanly; blends back in as rotation settles
    const spinDamp = saltoActive ? Math.max(0, Math.min(1, 1 - Math.abs(srot.x) / 200)) : 1;

    // --- eyes: cursor tracking with critically damped smooth springs + gentle idle glance ---
    let tx = 0, ty = 0;
    const a = anchorCenter();
    if (ptr && a && now() - ptrAt < 4000) {
      const dx = ptr.x - a.x, dy = ptr.y - a.y, dist = Math.hypot(dx, dy);
      if (dist > 0.5) { const k = Math.min(1, dist / 260); const an = Math.atan2(dy, dx); tx = Math.cos(an) * k; ty = Math.sin(an) * k; }
    } else {
      tx = 0.45 * Math.sin(time * 0.7); ty = 0.12 * Math.sin(time * 1.1); // idle glance when the pointer rests
    }
    ex.target = tx; ey.target = ty;
    stepSpring(ex, dt); stepSpring(ey, dt);

    // --- accessories ---
    const wantLupe = state === "peek" || state === "asking";
    const wantBrille = state === "working";
    for (const a of accs) {
      if (!a.elm) continue;
      const want = a.dir === 1 ? wantLupe : wantBrille;
      if (want && !a.on) { // enter: start below, then spring up (slight delay so the old one is seen flying off)
        a.on = true;
        if (a.o.x < 0.05) { a.x.x = 0; a.y.x = 32; a.r.x = -18 * a.dir; a.s.x = 0.65; }
        a.delay = a.o.x < 0.05 ? 0.06 : 0;
        setAcc(a, { duration: 0.45, bounce: 0.3 });
      } else if (!want && a.on) { // leave: fly off upward + sideways with a spin, fade out
        a.on = false; a.delay = 0;
        setAcc(a, { duration: 0.36, bounce: 0.05 });
      }
      if (a.delay > 0) { a.delay -= dt; }
      else {
        if (a.on) { a.x.target = 0; a.y.target = 0; a.r.target = 0; a.s.target = 1; a.o.target = 1; }
        else { a.x.target = 22 * a.dir; a.y.target = -28; a.r.target = 32 * a.dir; a.s.target = 0.85; a.o.target = 0; }
        for (const k of ["x", "y", "r", "s", "o"]) stepSpring(a[k], dt);
      }
      const vis = a.o.x > 0.01 || a.on;
      a.elm.style.opacity = Math.max(0, Math.min(1, a.o.x)).toFixed(3);
      a.elm.style.transform = "translate(" + a.x.x.toFixed(2) + "px," + a.y.x.toFixed(2) + "px) rotate(" + a.r.x.toFixed(2) + "deg) scale(" + Math.max(0.01, a.s.x).toFixed(3) + ")";
      a.elm.style.transformBox = "view-box";
      a.elm.style.transformOrigin = a.dir === 1 ? "38px 20px" : "28px 20px";
    }

    // --- opacity: slow fade while sinking, quick fade-in otherwise ---
    const down = isDown() && !saltoActive;
    op.target = down ? 0 : 1;
    setSpring(op, down ? 0.8 : 0.25, 0);
    stepSpring(op, dt);

    // --- write once per frame ---
    const stretch = Math.max(-0.12, Math.min(0.12, -sy.v / 2600));
    if (!saltoActive) mascot.style.opacity = Math.max(0, Math.min(1, op.x)).toFixed(3); else mascot.style.opacity = "";
    mascot.style.transform = "translate3d(0," + sy.x.toFixed(2) + "px,0) rotate(" + srot.x.toFixed(2) + "deg) scale(" + (1 - stretch * 0.8).toFixed(4) + "," + (1 + stretch).toFixed(4) + ")";
    body.style.transform = "translate3d(" + sway.x.toFixed(2) + "px," + bob.x.toFixed(2) + "px,0) rotate(" + (tilt.x * spinDamp).toFixed(2) + "deg)";
    const fx = faceT * spinDamp + ex.x * 1.2, fy = ey.x * 0.9;
    face.style.transform = "translate3d(" + fx.toFixed(2) + "px," + fy.toFixed(2) + "px,0)";
    for (const e of eyes) e.style.transform = "translate3d(" + (ex.x * 2.6).toFixed(2) + "px," + (ey.x * 1.8).toFixed(2) + "px,0)";
    const tuck = saltoActive ? (1 - spinDamp) * 22 : 0;
    if (earL) earL.style.transform = "rotate(" + (earLT * spinDamp - tuck).toFixed(2) + "deg)";
    if (earR) earR.style.transform = "rotate(" + (earRT * spinDamp + tuck).toFixed(2) + "deg)";

    schedule();
  }
  function schedule() {
    if (dead || rafId || !canRun || reduced()) return;
    if (doc.hidden) return;
    if (!visible()) return;
    rafId = win.requestAnimationFrame(frame);
  }
  function wake() {
    // going down must start even though Pip is "not visible" for the loop otherwise
    if (!saltoActive && isDown() && !descend && sy.target !== SINK_Y) { descend = true; setSpring(sy, 0.8, 0); sy.target = SINK_Y; }
    if (!rafId) last = now();
    schedule();
  }

  const onVis = () => { if (!doc.hidden) { last = now(); wake(); } };
  if (canRun) {
    if (!reduced()) dock.classList.add("pip-live"); // reduced motion: no rAF loop, CSS shows the resting state instantly
    if (typeof win.addEventListener === "function") {
      win.addEventListener("resize", invalidate);
      win.addEventListener("scroll", invalidate, { passive: true });
    }
    if (typeof doc.addEventListener === "function") doc.addEventListener("visibilitychange", onVis);
    mascot.addEventListener("mouseenter", () => { hover = true; wake(); });
    mascot.addEventListener("mouseleave", () => { hover = false; });
  }

  return {
    wake,
    invalidate,
    pointer(x, y) { ptr = { x, y }; ptrAt = now(); wake(); },
    pointerReset() { ptr = null; },
    launch() {
      if (!canRun || reduced()) return;
      // start from wherever Pip is (below the edge, or mid-descent): keep current position & velocity
      if (descend || sy.x > 40) { /* mid-descent or hidden: continue from current y */ }
      else if (!saltoActive && sy.x < 40) sy.x = Math.max(sy.x, 64);
      descend = false;
      saltoActive = true;
      mascot.classList.add("pip-salto");
      setSpring(sy, SALTO_Y.duration, SALTO_Y.bounce);
      srot.x = -360; srot.v = 0;
      sy.target = 0; srot.target = 0;
      sy.v = Math.min(sy.v, 0) - 1500; // upward impulse -> visible leap above the resting height
      srot.v = 820;
      anchorDirty = true;
      wake();
    },
    sink() { if (saltoActive) { sy.target = 0; srot.target = 0; } },
    get running() { return Boolean(rafId); },
    stop() {
      dead = true;
      if (rafId && typeof win.cancelAnimationFrame === "function") win.cancelAnimationFrame(rafId);
      rafId = 0;
      if (canRun && typeof win.removeEventListener === "function") {
        win.removeEventListener("resize", invalidate);
        win.removeEventListener("scroll", invalidate);
      }
      if (canRun && typeof doc.removeEventListener === "function") doc.removeEventListener("visibilitychange", onVis);
    },
  };
}
