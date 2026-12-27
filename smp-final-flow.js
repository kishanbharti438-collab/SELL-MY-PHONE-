/* Sell My Phone — final address gate and guided test entry */
(function(){
 "use strict";
 const $=id=>document.getElementById(id);
 const ids=["smpState","smpDistrict","smpTehsil","smpBlock","smpVillage"];
 const labels=["राज्य","जिला","तहसील","ब्लॉक","गाँव"];
 const manualIds=["","smpDistrictManual","smpTehsilManual","smpBlockManual","smpVillageManual"];
 const root=()=> $("tests");
 function valueFor(i){
  const select=$(ids[i]);
  const manual=manualIds[i]&&$(manualIds[i]);
  const useManual=manual&&getComputedStyle(manual).display!=="none";
  return String((useManual?manual.value:select?.value)||"").trim();
 }
 function complete(){return ids.every((_,i)=>valueFor(i).length>0);}
 function update(){
  const page=root(),launch=$("guidedTestLaunch"),save=$("smpSaveAddress");
  if(!page)return;
  let stored=false;try{const p=JSON.parse(localStorage.getItem("smp_selected_full_address_parts")||"[]");stored=Array.isArray(p)&&p.length===5&&p.every(x=>String(x||"").trim());}catch(e){}
  const ok=stored || (complete() && localStorage.getItem("smpAddressGateApproved")==="yes");
  page.classList.toggle("smp-address-locked",!ok);
  if(launch){
   launch.disabled=!ok;
   launch.style.display=ok?"block":"none";
   launch.setAttribute("aria-disabled",String(!ok));
   launch.title=ok?"पूरी मोबाइल जाँच शुरू करें":"पहले राज्य से गाँव तक पता सेव करें";
  }
  if(save){
   const locked=save.style.display==="none";
   const fieldsComplete=complete();
   if(locked)return;
   save.disabled=!fieldsComplete;
   save.setAttribute("aria-disabled",String(!fieldsComplete));
   save.style.opacity=fieldsComplete?"1":".55";
   save.textContent=fieldsComplete?"✓ पता सेव करें":"पहले पाँचों विकल्प चुनें";
  }
 }
 function bind(){
  ids.forEach((id,i)=>{
   [$(id),manualIds[i]&&$(manualIds[i])].filter(Boolean).forEach(el=>{
    el.addEventListener("change",()=>{localStorage.removeItem("smpAddressGateApproved");update();});
    el.addEventListener("input",()=>{localStorage.removeItem("smpAddressGateApproved");update();});
   });
  });
  const edit=$("smpEditAddress");
  if(edit&&!edit.dataset.finalGateBound){edit.dataset.finalGateBound="1";edit.addEventListener("click",()=>{try{localStorage.removeItem("smpAddressGateApproved");}catch(e){}update();},true);}
  const save=$("smpSaveAddress");
  if(save&&!save.dataset.finalGateBound){
   save.dataset.finalGateBound="1";
   save.addEventListener("click",()=>{
    setTimeout(()=>{
     let stored=false;try{const p=JSON.parse(localStorage.getItem("smp_selected_full_address_parts")||"[]");stored=Array.isArray(p)&&p.length===5&&p.every(x=>String(x||"").trim());}catch(e){}
     if(complete()&&stored){
      try{localStorage.setItem("smpAddressGateApproved","yes");}catch(e){}
      const note=$("smpAddressSuccess");
      if(note){note.textContent="✓ आपका पूरा पता सेव हो गया। अब नीचे ‘पूरी मोबाइल जाँच शुरू करें’ दबाएँ।";note.style.display="block";}
     }
     update();
    },80);
   });
  }
  const page=root();
  if(page&&!page.dataset.finalGateBound){
   page.dataset.finalGateBound="1";
   page.addEventListener("click",e=>{
    const launch=e.target.closest("#guidedTestLaunch");
    if(launch&&(!complete()||localStorage.getItem("smpAddressGateApproved")!=="yes")){
     e.preventDefault();e.stopImmediatePropagation();
     alert("मोबाइल टेस्ट शुरू करने से पहले राज्य, जिला, तहसील, ब्लॉक और गाँव चुनकर पता सेव करें।");
     $("smpTestLocation")?.scrollIntoView({behavior:"smooth",block:"start"});
    }
   },true);
  }
  try{const p=JSON.parse(localStorage.getItem("smp_selected_full_address_parts")||"[]");if(Array.isArray(p)&&p.length===5&&p.every(x=>String(x||"").trim()))localStorage.setItem("smpAddressGateApproved","yes");}catch(e){}
  update();
 }
 function wait(){
  if($("tests")&&$("smpSaveAddress")&&$("guidedTestLaunch")){bind();return;}
  setTimeout(wait,250);
 }
 if(document.readyState==="loading")document.addEventListener("DOMContentLoaded",wait,{once:true});else wait();
 const observer=new MutationObserver(()=>{if($("tests")&&$("smpSaveAddress"))bind();});
 observer.observe(document.documentElement,{childList:true,subtree:true});
 window.addEventListener("pageshow",update);
})();
