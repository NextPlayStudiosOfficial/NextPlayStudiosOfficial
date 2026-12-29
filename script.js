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

/* Community feedback form (Supabase REST API) */
const feedbackList = $("feedbackList");
function escapeHTML(value) {
  return String(value ?? "").replace(/[&<>"']/g, ch => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[ch]));
}
async function loadFeedback() {
  if (!CONFIG.supabaseUrl || !CONFIG.supabaseAnonKey) {
    feedbackList.innerHTML = '<p class="feedback-empty">Feedback service is being set up. Please check back soon.</p>';
    return;
  }
  try {
    const url = CONFIG.supabaseUrl.replace(/\/$/, "") + "/rest/v1/feedback?select=id,name,topic,message,created_at&order=created_at.desc&limit=50";
    const response = await fetch(url, {headers:{apikey:CONFIG.supabaseAnonKey}});
    if (!response.ok) throw new Error("Could not load feedback");
    const rows = await response.json();
    feedbackList.innerHTML = rows.length ? rows.map(item => '<article class="feedback-item"><div class="feedback-meta"><strong>'+escapeHTML(item.name)+'</strong><span>'+escapeHTML(item.topic)+'</span></div><p>'+escapeHTML(item.message)+'</p><small>'+new Date(item.created_at).toLocaleDateString()+'</small></article>').join("") : '<p class="feedback-empty">No feedback yet. Be the first to share your thoughts!</p>';
  } catch (error) { feedbackList.innerHTML = '<p class="feedback-empty">Feedback could not be loaded right now.</p>'; }
}
$("contactForm").addEventListener("submit", async e => {
  e.preventDefault();
  const name=$("name").value.trim(), topic=$("topic").value, message=$("message").value.trim(), status=$("formStatus");
  const empty=!name?$("name"):!message?$("message"):null;
  if(empty){status.textContent="Please enter your name and message.";empty.focus();return;}
  if(!CONFIG.supabaseUrl||!CONFIG.supabaseAnonKey){status.textContent="Feedback service is not connected yet.";return;}
  const button=$("sendBtn");button.disabled=true;button.textContent="Sending…";
  try {
    const response=await fetch(CONFIG.supabaseUrl.replace(/\/$/,"")+"/rest/v1/feedback",{method:"POST",headers:{apikey:CONFIG.supabaseAnonKey,"Content-Type":"application/json",Prefer:"return=minimal"},body:JSON.stringify({name,topic,message})});
    if(!response.ok) throw new Error("Feedback submission failed");
    $("contactForm").reset();status.textContent="Thank you! Your feedback has been submitted.";await loadFeedback();
  } catch(error){status.textContent="Could not send feedback. Please try again.";}
  finally{button.disabled=false;button.textContent="Send Feedback";}
});
loadFeedback();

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


/* City Rider PWA install button */
let cityRiderInstallPrompt = null;
const cityRiderInstallButton = $("installCityRiderBtn");
const cityRiderInstallNote = $("cityRiderInstallNote");
if ("serviceWorker" in navigator) {
  window.addEventListener("load", () => navigator.serviceWorker.register("./city-rider-sw.js").catch(() => {}));
}
window.addEventListener("beforeinstallprompt", event => {
  event.preventDefault();
  cityRiderInstallPrompt = event;
});
window.addEventListener("appinstalled", () => {
  cityRiderInstallPrompt = null;
  if (cityRiderInstallNote) cityRiderInstallNote.textContent = "City Rider is installed on your device.";
});
if (cityRiderInstallButton) {
  cityRiderInstallButton.addEventListener("click", async () => {
    if (!cityRiderInstallPrompt) {
      cityRiderInstallNote.textContent = "Install option पाने के लिए Chrome में इस वेबसाइट को खोलें। अगर Install prompt न आए, तो Chrome menu में Add to Home screen देखें।";
      return;
    }
    cityRiderInstallPrompt.prompt();
    await cityRiderInstallPrompt.userChoice;
    cityRiderInstallPrompt = null;
  });
}
