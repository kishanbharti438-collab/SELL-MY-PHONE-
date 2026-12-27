/* Sell My Phone — first-video parity: Offers & Promotions screen.
   Keeps the app's own branding. No third-party logos or unverified offers are shown. */
(function(){
  "use strict";
  const offers = [];
  function addStyles(){
    if(document.getElementById("smpOffersStyles")) return;
    const style=document.createElement("style");
    style.id="smpOffersStyles";
    style.textContent=`
      #smpOffersPage .smp-offers-hero{background:linear-gradient(135deg,#10345c,#087f83);color:#fff;border-radius:18px;padding:22px;margin-bottom:16px}
      #smpOffersPage .smp-offers-hero h2{color:#fff;margin:0 0 7px}
      #smpOffersPage .smp-offers-hero p{color:#d9f3f1;margin:0;line-height:1.6}
      #smpOffersPage .smp-offer-empty{background:#f8fafc;border:1px dashed #cbd5e1;border-radius:15px;padding:25px 16px;text-align:center;color:#475569}
      #smpOffersPage .smp-offer-empty strong{display:block;color:#183653;font-size:17px;margin:8px 0}
      #smpOffersPage .smp-offer-card{border:1px solid #e2e8f0;border-radius:14px;padding:16px;margin:12px 0;background:#fff}
      #smpOffersPage .smp-offer-card h3{margin:0 0 6px;color:#17385e}
      #smpOffersPage .smp-offer-card p{margin:0;color:#64748b;line-height:1.55}
    `;
    document.head.appendChild(style);
  }
  function ensurePage(){
    if(document.getElementById("smpOffersPage")) return;
    const main=document.querySelector("main");
    if(!main) return;
    const section=document.createElement("section");
    section.id="smpOffersPage";
    section.className="page hidden";
    section.innerHTML=`
      <div class="smp-offers-hero">
        <div style="font-size:12px;font-weight:800;letter-spacing:1.4px;opacity:.85">SELL MY PHONE</div>
        <h2>Offers &amp; Promotions</h2>
        <p>नए ऑफर और प्रमोशन यहाँ दिखाए जाएँगे। केवल सत्यापित और सक्रिय ऑफर ही प्रकाशित होंगे।</p>
      </div>
      <div class="card">
        <h2>आज के ऑफर</h2>
        <div id="smpOffersList" aria-live="polite"></div>
        <p class="small">किसी ऑफर की वैधता, पात्रता और शर्तें लागू होने पर उसी ऑफर में दिखाई जाएँगी।</p>
        <button type="button" class="secondary" id="smpOffersHomeBtn">होम पर वापस जाएँ</button>
      </div>`;
    const finish=document.getElementById("smpFinishPricePanel");
    if(finish&&finish.parentNode===main) main.insertBefore(section,finish);
    else main.appendChild(section);
    section.querySelector("#smpOffersHomeBtn").addEventListener("click",()=>window.showPage&&window.showPage("customer"));
    renderOffers();
  }
  function renderOffers(){
    const box=document.getElementById("smpOffersList");
    if(!box) return;
    box.replaceChildren();
    const active=offers.filter(o=>o&&o.active===true&&o.title&&o.description);
    if(!active.length){
      const empty=document.createElement("div");
      empty.className="smp-offer-empty";
      empty.innerHTML="<div style='font-size:32px'>🎁</div><strong>अभी कोई सक्रिय ऑफर उपलब्ध नहीं है</strong><span>नए ऑफर आने पर वे इसी पेज पर दिखाई देंगे।</span>";
      box.appendChild(empty);
      return;
    }
    active.forEach(o=>{
      const card=document.createElement("article");card.className="smp-offer-card";
      const title=document.createElement("h3");title.textContent=o.title;
      const desc=document.createElement("p");desc.textContent=o.description;
      card.append(title,desc);box.appendChild(card);
    });
  }
  function addEntryPoints(){
    document.querySelectorAll("[data-smp-open-offers]").forEach(el=>el.addEventListener("click",()=>window.showPage&&window.showPage("smpOffersPage")));
    const menu=document.querySelector(".more-menu-grid");
    if(menu&&!menu.querySelector("[data-smp-open-offers]")){
      const b=document.createElement("button");b.type="button";b.setAttribute("data-smp-open-offers","");
      b.innerHTML="<span>🎁</span><b>OFFERS &amp; PROMOTIONS</b>";
      b.addEventListener("click",()=>window.showPage&&window.showPage("smpOffersPage"));
      menu.insertBefore(b,menu.firstChild);
    }
    const hero=document.querySelector("#customer .hero-actions");
    if(hero&&!hero.querySelector("[data-smp-open-offers]")){
      const b=document.createElement("button");b.type="button";b.className="secondary";b.textContent="🎁 ऑफर और प्रमोशन देखें";
      b.setAttribute("data-smp-open-offers","");
      b.addEventListener("click",()=>window.showPage&&window.showPage("smpOffersPage"));
      hero.appendChild(b);
    }
  }
  function init(){addStyles();ensurePage();addEntryPoints();}
  if(document.readyState==="loading")document.addEventListener("DOMContentLoaded",init,{once:true});else init();
  window.smpRefreshOffers=renderOffers;
})();
