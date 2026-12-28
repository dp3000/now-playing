function xEditor({action, handle, session, ...args}) {
  // Only interact with the signed-in user's own profile and the visible Edit profile dialog.
  const path = "/" + handle;
  const editor = location.pathname === "/settings/profile";
  const fail = error => JSON.stringify({error});
  const ok = fields => JSON.stringify({ok:true, ...fields});
  const wait = () => JSON.stringify({waiting:true});
  if (location.origin !== "https://x.com" || (location.pathname !== path && !editor))
    return fail("Not on the selected X profile");
  const account = document.querySelector('nav a[aria-label="Profile"]');
  if (!account || account.pathname !== path) return fail("Check the signed-in X account");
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
    const images = assets();
    return images && !editor && !document.querySelector('[role=dialog]') ?
      ok({images}) : fail("Open your X profile with both photos and close any dialogs");
  }
  const dialogs = () => [...document.querySelectorAll('[role="dialog"]')];
  const button = (root, title) => [...root.querySelectorAll('button')].find(b =>
    b.innerText.trim() === title && b.getBoundingClientRect().width > 0);
  const same = (a,b) => a && b && a.avatar === b.avatar && a.header === b.header;
  const key = "__nowPlayingEditor";
  if (action === "open") {
    if (editor || dialogs().length || !same(assets(),args.before)) return fail("Profile changed before editing");
    const tx = {session, before:args.before, changed:[], submitted:false, touched:false};
    // Never save if the person using Chrome interacts with the editor during our transaction.
    tx.guard = event => {
      if (event.isTrusted && !tx.submitted && event.target.closest?.('[role="dialog"]')) tx.touched = true;
    };
    for (const type of ["pointerdown","keydown","paste"]) document.addEventListener(type, tx.guard, true);
    window[key] = tx;
    edit.click();
    return ok();
  }
  const tx = window[key];
  if (!tx || tx.session !== session) return fail("Lost the X edit session");
  const finish = () => {
    for (const type of ["pointerdown","keydown","paste"]) document.removeEventListener(type, tx.guard, true);
    delete window[key];
  };
  if (tx.touched) {
    finish();
    return fail("User took over the X editor. No save attempted");
  }
  if (action === "confirmed") {
    if (!tx.submitted) return fail("Not submitted");
    const after = assets();
    if (editor || dialogs().length || !after) return wait();
    if (!tx.changed.every(k => after[k] !== tx.before[k])) return wait();
    if (["avatar","header"].some(k => !tx.changed.includes(k) && after[k] !== tx.before[k]))
      return fail("Unexpected profile change after saving");
    finish();
    return ok({images:after});
  }
  const dlg = dialogs().find(d => d.querySelector('input[type=file][aria-label="Add avatar photo"]'));
  if (!editor || !dlg) return wait();
  const form = () => JSON.stringify([...dlg.querySelectorAll('input[type=text], textarea')].map(i=>[i.name,i.value]));
  const save = button(dlg, "Save");
  if (action === "ready") {
    if (!save || !dlg.querySelector('img[alt="@' + handle + '"]')) return wait();
    if (!save.disabled && save.getAttribute("aria-disabled") !== "true") return fail("X has unsaved changes");
    tx.original = form();
    return ok();
  }
  if (!tx.original || form() !== tx.original || tx.submitted) return fail("X profile form changed");
  const apply = dialogs().map(d=>button(d,"Apply")).find(Boolean);
  if (action === "upload") {
    if (apply || tx.pending) return wait();
    const label = args.field === "avatar" ? "Add avatar photo" : "Add banner photo";
    const field = dlg.querySelector('input[type=file][aria-label="' + label + '"]');
    if (!field) return fail("Missing X image picker");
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
    if (apply || !save || save.disabled || save.getAttribute("aria-disabled")==="true") return wait();
    if (tx.pending || !tx.changed.length || tx.changed.join() !== args.fields.join())
      return fail("Incorrect X images staged");
    if (action === "save") {
      tx.submitted = true;
      save.click();
    }
    return ok();
  }
  return fail("Unknown editor action");
}
