const $ = id => document.getElementById(id);
const header = $("header"), burger = $("burger"), nav = $("nav");

/* Mobile menu */
function setMenu(open) {
  header.classList.toggle("open", open);
  burger.setAttribute("aria-expanded", open);
  burger.setAttribute("aria-label", open ? "Close menu" : "Open menu");
}
burger.addEventListener("click", () => setMenu(!header.classList.contains("open")));
nav.addEventListener("click", e => e.target.closest("a") && setMenu(false));
addEventListener("keydown", e => e.key === "Escape" && setMenu(false));

/* Header background and active link */
const sections = [...document.querySelectorAll("main section")];
function onScroll() {
  header.classList.toggle("scrolled", scrollY > 20);
  let current = sections[0].id;
  sections.forEach(s => { if (s.getBoundingClientRect().top < innerHeight * 0.4) current = s.id; });
  if (innerHeight + scrollY >= document.documentElement.scrollHeight - 4) current = "contact";
  nav.querySelectorAll("a").forEach(a => a.classList.toggle("active", a.hash === "#" + current));
}
addEventListener("scroll", onScroll, { passive: true });
onScroll();

/* Entrance animation (content stays visible without it) */
if ("IntersectionObserver" in window) {
  const io = new IntersectionObserver(entries => entries.forEach(en => {
    if (en.isIntersecting) { en.target.classList.add("in"); io.unobserve(en.target); }
  }), { threshold: 0.15 });
  document.querySelectorAll(".reveal").forEach(el => {
    if (el.getBoundingClientRect().top > innerHeight) io.observe(el);
  });
}

/* Play Now */
$("playBtn").addEventListener("click", () => {
  if (CONFIG.cityRiderUrl) location.href = CONFIG.cityRiderUrl;
  else $("playDialog").showModal();
});

/* Contact form */
if (CONFIG.contactEmail) {
  $("sendBtn").textContent = "Open in email app";
  $("contactNote").textContent = "Email us at " + CONFIG.contactEmail;
}
$("contactForm").addEventListener("submit", async e => {
  e.preventDefault();
  const fields = [$("name"), $("message")];
  fields.forEach(f => f.setAttribute("aria-invalid", !f.value.trim()));
  const empty = fields.find(f => !f.value.trim());
  const status = $("formStatus");
  if (empty) {
    status.textContent = "Please enter your name and a message.";
    empty.focus();
    return;
  }
  const subject = "NextPlay Studios: " + $("topic").value;
  const body = $("message").value.trim() + "\n\nFrom: " + $("name").value.trim();
  if (CONFIG.contactEmail) {
    location.href = `mailto:${CONFIG.contactEmail}?subject=${encodeURIComponent(subject)}&body=${encodeURIComponent(body)}`;
    status.textContent = "Press send in your email app to finish.";
    return;
  }
  try {
    await navigator.clipboard.writeText(subject + "\n\n" + body);
    status.textContent = "Message copied. It has not been sent.";
  } catch {
    $("message").select();
    status.textContent = "Copying was blocked. Your message is selected, so copy it manually.";
  }
});

/* Hero background: a neon road grid running to the horizon */
const canvas = $("world"), ctx = canvas.getContext("2d");
const still = matchMedia("(prefers-reduced-motion: reduce)").matches;
let w, h, stars = [], visible = true;
function resize() {
  const dpr = Math.min(devicePixelRatio || 1, 2);
  w = canvas.clientWidth; h = canvas.clientHeight;
  canvas.width = w * dpr; canvas.height = h * dpr;
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  stars = Array.from({ length: Math.round(w / 14) }, () => [Math.random() * w, Math.random() * h * 0.65, Math.random() * 1.6 + 0.3]);
  draw(0);
}
function draw(t) {
  ctx.clearRect(0, 0, w, h);
  stars.forEach(([x, y, r], i) => {
    ctx.fillStyle = `rgba(190,200,255,${0.35 + 0.3 * Math.sin(t / 700 + i)})`;
    ctx.fillRect(x, y, r, r);
  });
  const horizon = h * 0.76, depth = h - horizon;
  ctx.lineWidth = 1;
  ctx.strokeStyle = "rgba(110,90,255,.4)";
  ctx.beginPath();
  for (let i = -12; i <= 12; i++) { ctx.moveTo(w / 2 + i * 14, horizon); ctx.lineTo(w / 2 + i * w * 0.16, h); }
  for (let i = 0; i < 9; i++) {
    const p = ((i + t / 900) % 9) / 9, y = horizon + p * p * depth;
    ctx.moveTo(0, y); ctx.lineTo(w, y);
  }
  ctx.stroke();
}
function loop(t) { if (visible) draw(t); requestAnimationFrame(loop); }
addEventListener("resize", resize);
resize();
if (!still) {
  if ("IntersectionObserver" in window) new IntersectionObserver(([e]) => visible = e.isIntersecting).observe(canvas);
  requestAnimationFrame(loop);
}

$("year").textContent = new Date().getFullYear();

/* Keeps a half-written message if the preview reloads */
const hot = window.claude?.hot, ids = ["name", "topic", "message"];
const restore = data => ids.forEach(id => { if (data?.[id]) $(id).value = data[id]; });
hot?.snapshot?.(() => Object.fromEntries(ids.map(id => [id, $(id).value])));
if (hot?.ready) hot.ready(restore); else restore(hot?.data);
