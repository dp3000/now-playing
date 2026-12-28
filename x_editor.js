function xEditor({action, handle, session, ...args}) {
  // Only interact with the signed-in user's own profile and the visible Edit profile dialog.
  const isProfile = pathname => pathname.replace(/\/$/, "").toLowerCase() === "/" + handle.toLowerCase();
  const editor = location.pathname === "/settings/profile";
  const fail = error => JSON.stringify({error});
  const ok = fields => JSON.stringify({ok:true, ...fields});
  const wait = () => JSON.stringify({waiting:true});
  if (location.origin !== "https://x.com" || (!isProfile(location.pathname) && !editor))
    return fail("Not on the selected X profile");
  const account = document.querySelector('nav a[aria-label="Profile"]');
  if (!account && action === "snapshot") return wait();
  if (!account || !isProfile(account.pathname)) return fail("Check the signed-in X account");
  const path = account.pathname.replace(/\/$/, "");
  const edit = document.querySelector('main a[href="/settings/profile"]');
  const profileImage = type => document.querySelector('main a[href="' + path + '/' + type + '"] img');
  const assets = () => {
    const avatar = profileImage("photo"), banner = profileImage("header_photo");
    if (!edit || !avatar || !banner) return null;
    const id = (image, folder) => {
      const url = new URL(image.src);
      if (url.origin !== "https://pbs.twimg.com" || !url.pathname.startsWith("/" + folder + "/"))
        return null;
      return url.pathname.split("/").slice(2, folder === "profile_images" ? 3 : 4).join("/");
    };
    const a = id(avatar, "profile_images"), b = id(banner, "profile_banners");
    return /^\d+$/.test(a) && /^\d+\/\d+$/.test(b) ? {avatar:a, header:b} : null;
  };
  if (action === "snapshot") {
    if (editor || document.querySelector('[role=dialog]')) return fail("Close the dialog on your X profile");
    const images = assets();
    return images ? ok({images}) : wait();
  }
  const dialogs = () => [...document.querySelectorAll('[role="dialog"]')];
  const button = (root, title) => [...root.querySelectorAll('button')].find(b =>
    b.innerText.trim() === title && b.getBoundingClientRect().width > 0);
  const same = (a,b) => a && b && a.avatar === b.avatar && a.header === b.header;
  const key = "__nowPlayingEditor";
  // In a hidden tab the crop overlay can wait indefinitely for an animation
  // frame. Give frames requested during this edit a timer fallback. Keep
  // native cancellation and revert on visibility, timeout or completion.
  function backgroundFrames(tx) {
    if (!document.hidden) return;
    const request = window.requestAnimationFrame, cancel = window.cancelAnimationFrame;
    const timers = new Map();
    function frame(fn) {
      if (!document.hidden || tx.touched || window[key] !== tx) return request.call(window, fn);
      const id = request.call(window, time => {
        clearTimeout(timers.get(id));
        timers.delete(id);
        fn(time);
      });
      timers.set(id, setTimeout(() => {
        timers.delete(id);
        cancel.call(window, id);
        fn(performance.now());
      }, 100));
      return id;
    }
    function stop(id) {
      clearTimeout(timers.get(id));
      timers.delete(id);
      cancel.call(window, id);
    }
    function restore() {
      if (window.requestAnimationFrame === frame) window.requestAnimationFrame = request;
      if (window.cancelAnimationFrame === stop) window.cancelAnimationFrame = cancel;
      for (const timer of timers.values()) clearTimeout(timer);
      timers.clear();
      clearTimeout(expiry);
      document.removeEventListener("visibilitychange", restore);
    }
    const expiry = setTimeout(restore, 60000);
    document.addEventListener("visibilitychange", restore);
    window.requestAnimationFrame = frame;
    window.cancelAnimationFrame = stop;
    tx.restore = restore;
  }
  if (action === "open") {
    if (editor || dialogs().length || !same(assets(),args.before)) return fail("Profile changed before editing");
    // A previous poll may have timed out without getting a chance to finish.
    window[key]?.cleanup?.();
    const tx = {session, before:args.before, changed:[], submitted:false, touched:false};
    // Never save if the person using Chrome interacts with the editor during our transaction.
    tx.guard = event => {
      if (event.isTrusted && !tx.submitted && event.target.closest?.('[role="dialog"]')) tx.touched = true;
    };
    const events = ["pointerdown","keydown","paste"];
    tx.cleanup = () => {
      tx.restore?.();
      for (const type of events) document.removeEventListener(type, tx.guard, true);
      if (window[key] === tx) delete window[key];
    };
    for (const type of events) document.addEventListener(type, tx.guard, true);
    window[key] = tx;
    backgroundFrames(tx);
    edit.click();
    return ok();
  }
  const tx = window[key];
  if (!tx || tx.session !== session) return fail("Lost the X edit session");
  const abort = error => {
    tx.cleanup();
    return fail(error);
  };
  if (tx.touched) return abort("User took over the X editor. No save attempted");
  if (action === "confirmed") {
    if (!tx.submitted) return abort("Not submitted");
    const after = assets();
    const notice = [...document.querySelectorAll('[role="alert"],[role="status"],[data-testid="toast"],[aria-live="assertive"],[aria-live="polite"]')]
      .flatMap(e => e.innerText.split("\n"))
      .find(text => /failed|error|limit|wrong|unable|try again|could not|not allowed|too many|forbidden|not permitted|can.t (?:save|update|change)|cannot/i.test(text));
    if (editor && notice) return abort("X: " + notice.slice(0, 120));
    if (editor || dialogs().length || !after) return wait();
    if (!tx.changed.every(k => after[k] !== tx.before[k])) return wait();
    if (["avatar","header"].some(k => !tx.changed.includes(k) && after[k] !== tx.before[k]))
      return abort("Unexpected profile change after saving");
    tx.cleanup();
    return ok({images:after});
  }
  const dlg = dialogs().find(d => d.querySelector('input[type=file][aria-label="Add avatar photo"]'));
  if (!editor || !dlg) return wait();
  const form = () => JSON.stringify([...dlg.querySelectorAll('input[type=text], textarea')].map(i=>[i.name,i.value]));
  const save = button(dlg, "Save");
  if (action === "ready") {
    if (!save || !dlg.querySelector('img[alt="@' + handle + '"]')) return wait();
    if (!save.disabled && save.getAttribute("aria-disabled") !== "true") return abort("X has unsaved changes");
    tx.original = form();
    return ok();
  }
  if (!tx.original || form() !== tx.original || tx.submitted) return abort("X profile form changed");
  // Require each new image to be loaded in the editor before moving on.
  const preview = field => [...dlg.querySelectorAll('img')].some(img =>
    img.src.startsWith("blob:") && img.complete && img.naturalWidth > 0 &&
    (field === "avatar" ? img.alt === "@" + handle : img.alt.endsWith("profile banner")));
  const apply = dialogs().map(d=>button(d,"Apply")).find(Boolean);
  if (action === "upload") {
    if (apply || tx.pending || !tx.changed.every(preview)) return wait();
    const label = args.field === "avatar" ? "Add avatar photo" : "Add banner photo";
    const field = dlg.querySelector('input[type=file][aria-label="' + label + '"]');
    if (!field) return abort("Missing X image picker");
    const bytes = Uint8Array.from(atob(args.image), c=>c.charCodeAt(0));
    const files = new DataTransfer();
    files.items.add(new File([bytes], args.field + ".jpg", {type:"image/jpeg"}));
    field.files = files.files;
    tx.pending = args.field;
    field.dispatchEvent(new Event("change", {bubbles:true}));
    return ok();
  }
  if (action === "apply") {
    if (!tx.pending || !apply || apply.disabled) return wait();
    apply.click();
    tx.changed.push(tx.pending);
    tx.pending = null;
    return ok();
  }
  if (action === "staged" || action === "save") {
    if (apply || !tx.changed.every(preview) || !save || save.disabled || save.getAttribute("aria-disabled")==="true") return wait();
    if (tx.pending || !tx.changed.length || tx.changed.join() !== args.fields.join())
      return abort("Incorrect X images staged");
    if (action === "save") {
      tx.submitted = true;
      save.click();
    }
    return ok();
  }
  return abort("Unknown editor action");
}
