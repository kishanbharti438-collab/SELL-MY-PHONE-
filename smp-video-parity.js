/* Sell My Phone — Offers & Promotions, backed by Firestore. */
(function(){
  "use strict";
  let offers=[];
  let db=null, auth=null, firestore=null, currentUser=null, loading=false;
  function addStyles(){
    if(document.getElementById("smpOffersStyles")) return;
    const style=document.createElement("style");style.id="smpOffersStyles";
    style.textContent=`
      #smpOffersPage .smp-offers-hero{background:linear-gradient(135deg,#10345c,#087f83);color:#fff;border-radius:18px;padding:22px;margin-bottom:16px}
      #smpOffersPage .smp-offers-hero h2{color:#fff;margin:0 0 7px}
      #smpOffersPage .smp-offers-hero p{color:#d9f3f1;margin:0;line-height:1.6}
      #smpOffersPage .smp-offer-empty{background:#f8fafc;border:1px dashed #cbd5e1;border-radius:15px;padding:25px 16px;text-align:center;color:#475569}
      #smpOffersPage .smp-offer-empty strong{display:block;color:#183653;font-size:17px;margin:8px 0}
      #smpOffersPage .smp-offer-card{border:1px solid #e2e8f0;border-radius:14px;padding:16px;margin:12px 0;background:#fff}
      #smpOffersPage .smp-offer-card h3{margin:0 0 6px;color:#17385e}
      #smpOffersPage .smp-offer-card p{margin:0;color:#64748b;line-height:1.55}
      #smpOffersAdmin{margin-top:14px}#smpOffersAdmin input,#smpOffersAdmin textarea{width:100%;margin:6px 0 12px}
    `;
    document.head.appendChild(style);
  }
  function ensurePage(){
    if(document.getElementById("smpOffersPage")) return;
    const main=document.querySelector("main");if(!main)return;
    const section=document.createElement("section");section.id="smpOffersPage";section.className="page hidden";
    section.innerHTML=`
      <div class="smp-offers-hero"><div style="font-size:12px;font-weight:800;letter-spacing:1.4px;opacity:.85">SELL MY PHONE</div><h2>Offers &amp; Promotions</h2><p>नए ऑफर और प्रमोशन यहाँ दिखाए जाएँगे। केवल सत्यापित और सक्रिय ऑफर ही प्रकाशित होंगे।</p></div>
      <div class="card"><h2>आज के ऑफर</h2><div id="smpOffersList" aria-live="polite"></div><p class="small">ऑफर की वैधता, पात्रता और शर्तें संबंधित ऑफर में पढ़ें।</p><button type="button" class="secondary" id="smpOffersRefreshBtn">ऑफर रीफ्रेश करें</button> <button type="button" class="secondary" id="smpOffersHomeBtn">होम पर वापस जाएँ</button></div>`;
    const finish=document.getElementById("smpFinishPricePanel");
    if(finish&&finish.parentNode===main)main.insertBefore(section,finish);else main.appendChild(section);
    section.querySelector("#smpOffersHomeBtn").addEventListener("click",()=>window.showPage&&window.showPage("customer"));
    section.querySelector("#smpOffersRefreshBtn").addEventListener("click",loadOffers);
    renderOffers();
  }
  function renderOffers(){
    const box=document.getElementById("smpOffersList");if(!box)return;box.replaceChildren();
    const active=offers.filter(o=>o&&o.active===true&&o.title&&o.description);
    if(!active.length){const empty=document.createElement("div");empty.className="smp-offer-empty";const icon=document.createElement("div");icon.textContent="🎁";icon.style.fontSize="32px";const strong=document.createElement("strong");strong.textContent="अभी कोई सक्रिय ऑफर उपलब्ध नहीं है";const span=document.createElement("span");span.textContent="नए ऑफर आने पर वे इसी पेज पर दिखाई देंगे।";empty.append(icon,strong,span);box.append(empty);return;}
    active.forEach(o=>{const card=document.createElement("article");card.className="smp-offer-card";const title=document.createElement("h3");title.textContent=o.title;const desc=document.createElement("p");desc.textContent=o.description;card.append(title,desc);box.append(card);});
  }
  function ensureAdminPanel(){
    const panel=document.getElementById("adminPanel");if(!panel||document.getElementById("smpOffersAdmin"))return;
    const wrap=document.createElement("div");wrap.id="smpOffersAdmin";wrap.className="result";
    wrap.innerHTML='<h3>🎁 ऑफर और प्रमोशन प्रबंधन</h3><label for="smpOfferTitle">ऑफर का नाम</label><input id="smpOfferTitle" maxlength="80" placeholder="जैसे: पुराने फोन पर विशेष ऑफर"><label for="smpOfferDescription">ऑफर की जानकारी और शर्तें</label><textarea id="smpOfferDescription" maxlength="700" rows="3" placeholder="ऑफर, पात्रता और अंतिम तारीख लिखें"></textarea><button type="button" id="smpOfferCreateBtn" class="green">ऑफर प्रकाशित करें</button><div id="smpOffersAdminList" aria-live="polite"></div>';
    const anchor=document.getElementById("smpCommissionAdmin");if(anchor&&anchor.parentNode===panel)panel.insertBefore(wrap,anchor);else panel.append(wrap);
    wrap.querySelector("#smpOfferCreateBtn").addEventListener("click",createOffer);
  }
  async function connectFirebase(){
    if(loading||db)return;loading=true;
    try{
      const [appMod,authMod,dbMod]=await Promise.all([
        import("https://www.gstatic.com/firebasejs/10.12.5/firebase-app.js"),
        import("https://www.gstatic.com/firebasejs/10.12.5/firebase-auth.js"),
        import("https://www.gstatic.com/firebasejs/10.12.5/firebase-firestore.js")
      ]);
      const app=appMod.getApp();auth=authMod.getAuth(app);db=dbMod.getFirestore(app);
      firestore=dbMod;
      authMod.onAuthStateChanged(auth,user=>{currentUser=user;ensureAdminPanel();loadOffers();});
    }catch(error){console.error("Offers service unavailable",error);}
    finally{loading=false;}
  }
  async function loadOffers(){
    const box=document.getElementById("smpOffersList");if(box)box.textContent="ऑफर लोड हो रहे हैं…";
    if(!db){if(box)box.textContent="ऑफर सेवा से कनेक्शन नहीं हुआ। पेज रीफ्रेश करें।";return;}
    try{
      const ref=firestore.collection(db,"Offers");
      const snap=currentUser&&currentUser.email==="kishanbharti438@gmail.com"
        ?await firestore.getDocs(ref)
        :await firestore.getDocs(firestore.query(ref,firestore.where("active","==",true)));
      offers=[];snap.forEach(d=>offers.push({id:d.id,...d.data()}));renderOffers();renderAdminOffers();
    }catch(error){console.error(error);if(box)box.textContent="ऑफर लोड नहीं हुए: "+error.message;}
  }
  async function createOffer(){
    const title=document.getElementById("smpOfferTitle")?.value.trim(),description=document.getElementById("smpOfferDescription")?.value.trim();
    const status=document.getElementById("smpOffersAdminList");
    if(!currentUser||currentUser.email!=="kishanbharti438@gmail.com"){if(status)status.textContent="Admin Login आवश्यक है।";return;}
    if(!title||title.length>80||!description||description.length>700){if(status)status.textContent="ऑफर का नाम और पूरी जानकारी भरें।";return;}
    const button=document.getElementById("smpOfferCreateBtn");button.disabled=true;
    try{await firestore.addDoc(firestore.collection(db,"Offers"),{title,description,active:true,createdAt:firestore.serverTimestamp(),updatedAt:firestore.serverTimestamp()});document.getElementById("smpOfferTitle").value="";document.getElementById("smpOfferDescription").value="";await loadOffers();}
    catch(error){if(status)status.textContent="ऑफर प्रकाशित नहीं हुआ: "+error.message;}
    finally{button.disabled=false;}
  }
  function renderAdminOffers(){
    const box=document.getElementById("smpOffersAdminList");if(!box)return;
    if(!currentUser||currentUser.email!=="kishanbharti438@gmail.com"){box.textContent="ऑफर बदलने के लिए Admin Login करें।";return;}
    box.replaceChildren();
    if(!offers.length){box.textContent="अभी कोई ऑफर रिकॉर्ड नहीं है।";return;}
    offers.forEach(o=>{const row=document.createElement("div");row.className="request";const p=document.createElement("p");p.textContent=o.title+" — "+(o.active?"सक्रिय":"बंद");const b=document.createElement("button");b.type="button";b.className="secondary";b.textContent=o.active?"ऑफर बंद करें":"फिर सक्रिय करें";b.addEventListener("click",async()=>{b.disabled=true;try{await firestore.updateDoc(firestore.doc(db,"Offers",o.id),{active:!o.active,updatedAt:firestore.serverTimestamp()});await loadOffers();}catch(error){b.disabled=false;p.textContent="अपडेट नहीं हुआ: "+error.message;}});row.append(p,b);box.append(row);});
  }
  function addEntryPoints(){
    // Bind any existing entry point exactly once.
    document.querySelectorAll("[data-smp-open-offers]").forEach(el=>{
      if(el.dataset.smpBound)return;
      el.dataset.smpBound="1";
      el.addEventListener("click",()=>{if(window.showPage)window.showPage("smpOffersPage");loadOffers();});
    });
    // Current home screen uses #homeFeatureTiles (not the older .hero-actions layout).
    const tiles=document.getElementById("homeFeatureTiles");
    if(tiles&&!tiles.querySelector("[data-smp-open-offers]")){
      const tile=document.createElement("button");
      tile.type="button";
      tile.className="home-v2-tile";
      tile.setAttribute("data-smp-open-offers","");
      tile.setAttribute("data-feature","ऑफर प्रमोशन छूट offers promotions");
      tile.innerHTML='<span class="home-v2-tile-icon status">🎁</span><strong>ऑफर और प्रमोशन</strong><small>नए ऑफर और उपलब्ध सुविधाएँ देखें</small><b>ऑफर देखें →</b>';
      tiles.appendChild(tile);
    }
    // Support older layouts too, without depending on them.
    const menu=document.querySelector(".more-menu-grid");
    if(menu&&!menu.querySelector("[data-smp-open-offers]")){
      const b=document.createElement("button");b.type="button";b.setAttribute("data-smp-open-offers","");
      b.innerHTML="<span>🎁</span><b>OFFERS &amp; PROMOTIONS</b>";menu.insertBefore(b,menu.firstChild);
    }
  }
  function init(){addStyles();ensurePage();addEntryPoints();connectFirebase();}
  if(document.readyState==="loading")document.addEventListener("DOMContentLoaded",init,{once:true});else init();
  window.smpRefreshOffers=loadOffers;
})();