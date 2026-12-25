/* Sell My Phone — Advanced inspection tools (staging)
   Browser-only checks. A PASS means the browser exposed/ran the test, not a guarantee of hardware condition. */
(()=> {
  const install=()=>{
    const host=document.querySelector("#tests .card");
    if(!host || document.getElementById("advancedInspection")) return;
    const section=document.createElement("section");
    section.id="advancedInspection";
    section.className="result";
    section.innerHTML=`
      <h3>🧪 Advanced Mobile Inspection</h3>
      <p class="small">हर टेस्ट का नतीजा अलग दिखेगा। अनुमति या ब्राउज़र सपोर्ट न मिलने पर “जाँच उपलब्ध नहीं” दिखेगा—ऐप अनुमान से PASS नहीं बताएगा।</p>
      <div class="result"><b>डिस्प्ले रंग और पिक्सल</b><p>लाल, हरा, नीला, सफेद और काला रंग देखकर डेड/अटके पिक्सल जाँचें।</p><button type="button" id="advScreen">फुल स्क्रीन टेस्ट शुरू करें</button></div>
      <div class="result"><b>टच ग्रिड टेस्ट</b><p>हर खाने पर उंगली फेरें। छुए गए खाने गिनेंगे।</p><div id="advTouchGrid" style="display:grid;grid-template-columns:repeat(5,1fr);gap:5px;touch-action:pan-y"></div><p id="advTouchStatus" aria-live="polite">अभी जाँच बाकी है।</p><button type="button" class="secondary" id="advTouchReset">टच टेस्ट रीसेट</button></div>
      <div class="result"><b>फ्रंट / बैक कैमरा</b><select id="advCameraFacing"><option value="environment">बैक कैमरा</option><option value="user">फ्रंट कैमरा</option></select><button type="button" id="advCameraStart">कैमरा जाँचें</button><button type="button" class="secondary" id="advCameraStop">कैमरा बंद करें</button><video id="advCameraView" playsinline autoplay muted style="display:none;width:100%;max-width:320px;margin-top:8px;border-radius:10px"></video><p id="advCameraStatus" aria-live="polite">अभी जाँच बाकी है।</p></div>
      <div class="result"><b>स्पीकर टेस्ट</b><p>टोन चलाकर सुनें कि आवाज आ रही है या नहीं।</p><button type="button" id="advSpeaker">टेस्ट टोन चलाएँ</button><p id="advSpeakerStatus" aria-live="polite">यूज़र को आवाज खुद सुनकर पुष्टि करनी होगी।</p></div>
      <div class="result"><b>मोशन / ओरिएंटेशन सेंसर</b><button type="button" id="advSensors">सेंसर अनुमति लेकर जाँचें</button><p id="advSensorStatus" aria-live="polite">अभी जाँच बाकी है।</p></div>
      <div class="result"><b>बैटरी और कनेक्शन</b><button type="button" id="advBattery">बैटरी जानकारी</button><p id="advBatteryStatus" aria-live="polite">अभी जाँच बाकी है।</p><button type="button" id="advConnection">ऑनलाइन कनेक्शन जाँचें</button><p id="advConnectionStatus" aria-live="polite">अभी जाँच बाकी है।</p></div>
      <div class="result"><b>फोन की बेसिक जानकारी</b><p>ब्राउज़र जितनी जानकारी देगा, उतनी ही दिखाई जाएगी।</p><button type="button" id="advDeviceInfo">डिवाइस जानकारी देखें</button><p id="advDeviceStatus" aria-live="polite">अभी जाँच बाकी है।</p></div>
      <div class="result"><b>वाइब्रेशन टेस्ट</b><p>फोन वाइब्रेट होता है या नहीं जाँचें।</p><button type="button" id="advVibrate">वाइब्रेशन चलाएँ</button><p id="advVibrateStatus" aria-live="polite">अभी जाँच बाकी है।</p></div>
      <div class="result"><b>नेटवर्क जानकारी</b><button type="button" id="advNetworkInfo">नेटवर्क स्थिति देखें</button><p id="advNetworkInfoStatus" aria-live="polite">अभी जाँच बाकी है।</p></div>
      <div class="result"><b>GPS / लोकेशन अनुमति टेस्ट</b><p>यह टेस्ट केवल आपकी अनुमति से लोकेशन एक्सेस करेगा। लोकेशन सर्वर पर नहीं भेजी जाएगी।</p><button type="button" id="advGps">GPS अनुमति जाँचें</button><p id="advGpsStatus" aria-live="polite">अभी जाँच बाकी है।</p></div>
      <div class="result"><b>जाँच सारांश</b><p id="advSummary">अभी कोई नया टेस्ट पूरा नहीं हुआ।</p><button type="button" class="green" id="advPrint">रिपोर्ट प्रिंट / PDF सेव</button><p class="small">यह रिपोर्ट केवल इस डिवाइस पर तैयार होती है; अपने आप सर्वर पर अपलोड नहीं होती। IMEI, लॉक/चोरी स्थिति, वास्तविक बैटरी क्षमता और पानी से नुकसान इस ब्राउज़र से प्रमाणित नहीं किए जा सकते।</p></div>`;
    host.appendChild(section);
    const results={};
    const status=(id,text,key,value)=>{document.getElementById(id).textContent=text;if(key)results[key]=value;document.getElementById("advSummary").textContent=Object.entries(results).map(([k,v])=>k+": "+v).join(" | ")||"अभी कोई नया टेस्ट पूरा नहीं हुआ।";};
    document.getElementById("advScreen").onclick=()=>{
      const colors=["red","lime","blue","white","black"];let i=0;
      const layer=document.createElement("div");layer.style.cssText="position:fixed;inset:0;z-index:100000;display:grid;place-items:center;font-size:22px;font-weight:bold;color:white;background:red";
      const draw=()=>{layer.style.background=colors[i];layer.style.color=i===3?"black":"white";layer.textContent=colors[i].toUpperCase()+" — अगला रंग देखने के लिए टैप करें";};
      layer.onclick=()=>{i++;if(i>=colors.length){layer.remove();status("advSummary","डिस्प्ले रंग टेस्ट: यूज़र ने पूरा किया","डिस्प्ले","यूज़र पुष्टि बाकी");return;}draw();};draw();document.body.appendChild(layer);
    };
    const grid=document.getElementById("advTouchGrid");let touched=new Set();
    const buildGrid=()=>{grid.innerHTML="";touched.clear();for(let i=0;i<25;i++){const b=document.createElement("button");b.type="button";b.textContent=String(i+1);b.style.cssText="padding:12px 0;background:#dbeafe;color:#1e3a8a;border:1px solid #93c5fd";b.onclick=()=>{touched.add(i);b.style.background="#15803d";b.style.color="white";document.getElementById("advTouchStatus").textContent="छुए गए खाने: "+touched.size+"/25";if(touched.size===25)status("advTouchStatus","सभी 25 खाने छुए गए। टच रिस्पॉन्स मिला।","टच","25/25 छुए");};grid.appendChild(b);}};
    buildGrid();document.getElementById("advTouchReset").onclick=buildGrid;
    let stream=null;
    const stopCamera=()=>{if(stream){stream.getTracks().forEach(t=>t.stop());stream=null;}document.getElementById("advCameraView").srcObject=null;document.getElementById("advCameraView").style.display="none";};
    document.getElementById("advCameraStart").onclick=async()=>{try{stopCamera();if(!navigator.mediaDevices?.getUserMedia)throw Error("इस ब्राउज़र में कैमरा API उपलब्ध नहीं");stream=await navigator.mediaDevices.getUserMedia({video:{facingMode:document.getElementById("advCameraFacing").value},audio:false});const v=document.getElementById("advCameraView");v.srcObject=stream;v.style.display="block";status("advCameraStatus","कैमरा स्ट्रीम चालू हुई; तस्वीर साफ है या नहीं खुद देखें।","कैमरा","स्ट्रीम चालू — दृश्य पुष्टि बाकी");}catch(e){status("advCameraStatus","जाँच उपलब्ध नहीं: "+e.message,"कैमरा","उपलब्ध नहीं");}};
    document.getElementById("advCameraStop").onclick=()=>{stopCamera();document.getElementById("advCameraStatus").textContent="कैमरा बंद किया गया।";};
    document.getElementById("advSpeaker").onclick=()=>{try{const C=window.AudioContext||window.webkitAudioContext;if(!C)throw Error("ऑडियो टेस्ट उपलब्ध नहीं");const c=new C();const o=c.createOscillator(),g=c.createGain();o.frequency.value=880;g.gain.value=.12;o.connect(g);g.connect(c.destination);o.start();setTimeout(()=>{o.stop();c.close();},700);status("advSpeakerStatus","टोन बजाई गई। आवाज सुनाई दी या नहीं यूज़र पुष्टि करे।","स्पीकर","टोन बजाई — सुनने की पुष्टि बाकी");}catch(e){status("advSpeakerStatus","जाँच उपलब्ध नहीं: "+e.message,"स्पीकर","उपलब्ध नहीं");}};
    document.getElementById("advSensors").onclick=async()=>{try{if(typeof DeviceMotionEvent==="undefined"&&typeof DeviceOrientationEvent==="undefined")throw Error("सेंसर API उपलब्ध नहीं");if(typeof DeviceMotionEvent!=="undefined"&&typeof DeviceMotionEvent.requestPermission==="function"){const p=await DeviceMotionEvent.requestPermission();if(p!=="granted")throw Error("अनुमति नहीं मिली");}let done=false;const handler=e=>{if(done)return;done=true;window.removeEventListener("devicemotion",handler);window.removeEventListener("deviceorientation",handler);const vals=e.accelerationIncludingGravity||e;status("advSensorStatus","सेंसर इवेंट मिला। फोन हिलाकर/घुमाकर पुष्टि करें।","सेंसर","इवेंट मिला — मैनुअल पुष्टि बाकी");};window.addEventListener("devicemotion",handler,{once:true});window.addEventListener("deviceorientation",handler,{once:true});setTimeout(()=>{if(!done)status("advSensorStatus","कोई सेंसर डेटा नहीं मिला; डिवाइस/ब्राउज़र अनुमति सीमित हो सकती है।","सेंसर","डेटा नहीं मिला");},5000);}catch(e){status("advSensorStatus","जाँच उपलब्ध नहीं: "+e.message,"सेंसर","उपलब्ध नहीं");}};
    document.getElementById("advBattery").onclick=async()=>{try{if(!navigator.getBattery)throw Error("बैटरी API इस ब्राउज़र में उपलब्ध नहीं");const b=await navigator.getBattery();const t="चार्ज "+Math.round(b.level*100)+"% | चार्जिंग: "+(b.charging?"हाँ":"नहीं");status("advBatteryStatus",t,"बैटरी",t);}catch(e){status("advBatteryStatus","जाँच उपलब्ध नहीं: "+e.message,"बैटरी","उपलब्ध नहीं");}};
    document.getElementById("advConnection").onclick=async()=>{try{if(!navigator.onLine)throw Error("डिवाइस ऑफलाइन है");const r=await fetch("./robots.txt?inspection="+Date.now(),{cache:"no-store"});if(!r.ok)throw Error("वेबसाइट से जवाब नहीं मिला");status("advConnectionStatus","वेबसाइट कनेक्शन सफल।","कनेक्शन","सफल");}catch(e){status("advConnectionStatus","जाँच पूरी नहीं हुई: "+e.message,"कनेक्शन","जाँच विफल");}};
    document.getElementById("advDeviceInfo").onclick=()=>{
      const n=navigator,s=screen;
      const rows=[
        "प्लेटफॉर्म: "+(n.userAgentData?.platform||n.platform||"उपलब्ध नहीं"),
        "ब्राउज़र: "+(n.userAgentData?.brands?.map(x=>x.brand+" "+x.version).join(", ")||"सीमित जानकारी"),
        "स्क्रीन: "+(s.width&&s.height?s.width+" × "+s.height:"उपलब्ध नहीं"),
        "लॉजिकल CPU कोर: "+(n.hardwareConcurrency||"उपलब्ध नहीं"),
        "डिवाइस RAM संकेत: "+(n.deviceMemory?n.deviceMemory+" GB (अनुमानित)":"उपलब्ध नहीं"),
        "भाषा: "+(n.language||"उपलब्ध नहीं")
      ];
      status("advDeviceStatus",rows.join(" | "),"डिवाइस जानकारी","ब्राउज़र जानकारी दिखाई गई");
    };
    document.getElementById("advVibrate").onclick=()=>{
      if(typeof navigator.vibrate!=="function"){status("advVibrateStatus","इस ब्राउज़र/फोन में वाइब्रेशन API उपलब्ध नहीं।","वाइब्रेशन","उपलब्ध नहीं");return;}
      const ok=navigator.vibrate([180,90,180]);
      status("advVibrateStatus",ok?"वाइब्रेशन कमांड भेजी गई। फोन में कंपन महसूस हुआ या नहीं खुद पुष्टि करें।":"ब्राउज़र ने वाइब्रेशन कमांड स्वीकार नहीं की।","वाइब्रेशन",ok?"कमांड भेजी — पुष्टि बाकी":"कमांड असफल");
    };
    document.getElementById("advNetworkInfo").onclick=()=>{
      const c=navigator.connection||navigator.mozConnection||navigator.webkitConnection;
      const info=["ऑनलाइन: "+(navigator.onLine?"हाँ":"नहीं")];
      if(c){info.push("कनेक्शन: "+(c.effectiveType||"अज्ञात"));if(c.downlink)info.push("डाउनलिंक: "+c.downlink+" Mbps");if(c.rtt)info.push("RTT: "+c.rtt+" ms");if(c.saveData!==undefined)info.push("डेटा सेवर: "+(c.saveData?"चालू":"बंद"));}
      else info.push("विस्तृत नेटवर्क विवरण इस ब्राउज़र में उपलब्ध नहीं।");
      status("advNetworkInfoStatus",info.join(" | "),"नेटवर्क विवरण",navigator.onLine?"ऑनलाइन":"ऑफलाइन");
    };
    document.getElementById("advGps").onclick=()=>{
      if(!navigator.geolocation){status("advGpsStatus","इस ब्राउज़र में GPS/लोकेशन API उपलब्ध नहीं।","GPS","उपलब्ध नहीं");return;}
      status("advGpsStatus","लोकेशन अनुमति माँगी जा रही है...","GPS","अनुमति लंबित");
      navigator.geolocation.getCurrentPosition(
        p=>status("advGpsStatus","लोकेशन अनुमति मिली। सटीकता लगभग "+Math.round(p.coords.accuracy)+" मीटर। निर्देशांक इस रिपोर्ट में नहीं दिखाए जाते।","GPS","अनुमति मिली"),
        e=>status("advGpsStatus","लोकेशन नहीं मिली: "+(e.code===1?"अनुमति अस्वीकार":e.message),"GPS","अनुमति/सिग्नल नहीं मिला"),
        {enableHighAccuracy:true,timeout:10000,maximumAge:0}
      );
    };
    document.getElementById("advPrint").onclick=()=>window.print();
    window.addEventListener("beforeunload",stopCamera);
  };
  if(document.readyState==="loading")document.addEventListener("DOMContentLoaded",install);else install();
  const observer=new MutationObserver(install);observer.observe(document.documentElement,{childList:true,subtree:true});
})();