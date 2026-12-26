# Sell My Phone

पुराने मोबाइल खरीदने-बेचने, बिक्री रिक्वेस्ट, मोबाइल टेस्ट और Admin प्रबंधन के लिए हिंदी वेब ऐप।

## Live website
https://kishanbharti438-collab.github.io/SELL-MY-PHONE-/

## Features
- ग्राहक भारत के किसी भी शहर से मोबाइल बेचने की रिक्वेस्ट भेज सकता है।
- विक्रेता Marketplace में फोन की लिस्टिंग बना सकता है; Admin की मंजूरी के बाद खरीदार उसे देख सकते हैं।
- खरीदार मोबाइल खोजकर विक्रेता को खरीदने की रुचि भेज सकता है। विक्रेता स्वीकार करे तभी उसका संपर्क नंबर खरीदार को दिखता है।
- Admin लिस्टिंग, खरीदार की रिक्वेस्ट, पूरी हुई डील और कमीशन रिकॉर्ड नियंत्रित कर सकता है।
- Marketplace कमीशन की शुरुआती दर 5% है; Admin इसे 0–30% के बीच बदल सकता है। कमीशन अभी मैन्युअल रूप से दर्ज/वसूल किया जाता है, कोई payment gateway जुड़ा नहीं है।
- Admin रिक्वेस्ट देख सकता है, स्टेटस बदल सकता है और ग्राहक के लिए ऑफर कीमत दर्ज कर सकता है।
- स्क्रीन, टच, कैमरा, माइक्रोफोन, बैटरी और इंटरनेट के बेसिक टेस्ट।
- मोबाइल पर Install / Add to Home Screen के लिए PWA manifest और service worker।
- Google Search के लिए title, description, canonical URL, robots.txt और sitemap.xml।

## Firebase setup required
यह ऐप Firebase Authentication और Cloud Firestore इस्तेमाल करता है।
1. Firebase Authentication में Anonymous और Email/Password sign-in चालू करें।
2. Admin email `kishanbharti438@gmail.com` को Firebase Authentication में user के रूप में बनाएं।
3. Firebase Console में Cloud Firestore database बनाएं।
4. इस repository की `firestore.rules` फाइल के नियम Firebase Console → Firestore Database → Rules में प्रकाशित करें।
5. Firebase Project Settings → Your apps → Web App से सही Firebase config की पुष्टि करें। Web API key को Google Cloud Console में enabled APIs और API key restrictions के साथ जाँचें।
6. `firestore.rules` में Admin के लिए status, offerPrice, Marketplace listings, buyer enquiries और commission ledger के नियम हैं। हर बदलाव के बाद इस फाइल के नवीनतम नियम Firebase Console → Firestore Database → Rules में प्रकाशित करें।

## Publishing notes
- GitHub Pages वेबसाइट Android browser में खुलती है और समर्थित डिवाइसों पर Home Screen पर install हो सकती है।
- Google Search में दिखने के लिए Google Search Console में साइट जोड़कर ownership verify करें और sitemap submit करें। Indexing में समय लग सकता है; इसकी गारंटी नहीं है।
- Google Play Store पर ऐप प्रकाशित करने के लिए अलग Android package, signing, Play Console developer account और store review की जरूरत होती है। यह GitHub Pages deployment अपने-आप Play Store listing नहीं बनाता।

## Privacy and security
- वैकल्पिक ग्राहक फोटो Supabase Storage के सार्वजनिक `phone-photos` bucket में अपलोड होती है। फोटो लिंक सार्वजनिक है; निजी दस्तावेज़ या संवेदनशील तस्वीरें अपलोड न करें।
- Admin password या Firebase service-account private key को repository में न रखें।
- Firestore में MarketplaceListings, BuyerEnquiries, MarketplaceCommissions और AppSettings collections उपयोग होते हैं।
- Marketplace में विक्रेता का नंबर सार्वजनिक नहीं दिखता; खरीदार की रिक्वेस्ट स्वीकार होने पर ही खरीदार को दिखाया जाता है।
- कमीशन दर Admin बदल सकता है; कमीशन का भुगतान/प्राप्ति अभी मैन्युअल रूप से Admin दर्ज करता है।
