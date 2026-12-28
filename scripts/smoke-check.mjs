import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";
import assert from "node:assert/strict";

const html=fs.readFileSync("index.html","utf8");
const parity=fs.readFileSync("smp-video-parity.js","utf8");
const rules=fs.readFileSync("firestore.rules","utf8");
const requiredIds=["customer","tests","smpTestLocation","marketplacePage","admin","promoter","myRequests","smpPhysicalDeclaration","smpCommissionAdmin","smpSellerListingForm","smpListings","smpEnquiries"];
for(const id of requiredIds) assert.match(html,new RegExp(`id=["']${id}["']`),`Missing required app section/control: ${id}`);
assert.match(html,/Created &amp; Managed by Bhumi Pandit/,"Creator credit missing");
assert.doesNotMatch(html,/id=["']phoneLogin["']/,"Obsolete profile gate is still present");
assert.match(html,/Object\.keys\(physicalDeclaration\.answers\)\.length!==12/,"12-answer Physical Declaration gate missing");
assert.match(html,/smpSendLoginOtp/,"OTP send function missing");
assert.match(html,/smpVerifyLoginOtp/,"OTP verify function missing");
assert.match(html,/phone-photos/,"Phone photo upload path missing");
assert.match(html,/लिस्टिंग संपादित करें/,"Seller edit control missing");
assert.match(html,/लिस्टिंग हटाएँ/,"Seller delete control missing");
assert.match(parity,/collection\(db,"Offers"\)/,"Firestore-backed Offers collection missing");
assert.match(parity,/ऑफर प्रकाशित करें/,"Admin offer publishing control missing");
assert.match(rules,/match \/Offers\/{offerId}/,"Offers Firestore rules missing");
assert.match(rules,/resource\.data\.sellerUid == request\.auth\.uid/,"Seller ownership rule missing");
assert.match(rules,/allow delete: if request\.auth != null[\s\S]*?resource\.data\.status == "available"/,"Seller delete rule not restricted to owner's available listing");
const requiredControls=["smpState","smpDistrict","smpTehsil","smpBlock","smpVillage","smpSaveAddress","testFullscreen","guidedTest","guidedSkipConfirm","adminPassword","adminPanel","homeFeatureTiles"];
for(const id of requiredControls) assert.match(html,new RegExp(`id=["']${id}["']`),`Missing required control: ${id}`);
for(const label of ["ABOUT US","ABOUT DEVICE","SHARE","MY ADDRESS","PROMOTER LOGIN","PICKUP MODE","DIAGNOSIS MODE","LOGOUT"]) assert.ok(html.includes(label),`Missing menu option: ${label}`);
assert.match(html,/hardwareTest\('video-front'\)/,"Front camera test missing");
assert.match(html,/hardwareTest\('video-back'\)/,"Back camera test missing");
assert.match(html,/smp-address-locked/,"Address gate for mobile tests missing");
assert.match(html,/state.*district.*tehsil.*block.*village/i,"State-to-village address flow missing");
assert.match(html,/data-mobile-page/,"Mobile bottom navigation missing");
const moduleStart=html.indexOf('<script type="module">');
const moduleEnd=moduleStart<0?-1:html.indexOf("</script>",moduleStart);
assert.ok(moduleStart>=0&&moduleEnd>moduleStart,"No inline module script found");
const tmp=path.join(os.tmpdir(),"smp-inline-check.mjs");
fs.writeFileSync(tmp,html.slice(moduleStart+'<script type="module">'.length,moduleEnd));
for(const [label,file] of [["index inline module",tmp],["offers script","smp-video-parity.js"]]){
  const result=spawnSync(process.execPath,["--check",file],{encoding:"utf8"});
  if(result.status!==0){console.error(label+" syntax error:\n"+result.stderr);process.exit(result.status||1);}
  console.log("PASS syntax: "+label);
}

const repairMarker='id="smp-final-navigation-repair-v1"';
const repairAt=html.indexOf(repairMarker);
const reportEnd=html.indexOf("</body></html>");
const bodyClose=html.lastIndexOf("</body>");
assert.ok(repairAt>reportEnd && repairAt<bodyClose,"Final navigation repair must be a real script after the report HTML string and before </body>");
const repairTag=html.lastIndexOf("<script",repairAt);
const repairOpenEnd=html.indexOf(">",repairTag);
const repairClose=html.indexOf("</script>",repairOpenEnd);
assert.ok(repairTag>=0 && repairClose>repairOpenEnd,"Final navigation repair script is not properly closed");
const repairTmp=path.join(os.tmpdir(),"smp-navigation-repair-check.mjs");
fs.writeFileSync(repairTmp,html.slice(repairOpenEnd+1,repairClose));
const repairSyntax=spawnSync(process.execPath,["--check",repairTmp],{encoding:"utf8"});
if(repairSyntax.status!==0){console.error("navigation repair syntax error:\\n"+repairSyntax.stderr);process.exit(repairSyntax.status||1);}
console.log("PASS final navigation repair placement and syntax");

console.log("PASS required screens, auth hooks, declaration, seller controls, offers and rules smoke checks");
