var lang='ar';try{lang=localStorage.getItem('wglang')||(/^ar/i.test(navigator.language||'')?'ar':'en')}catch(e){lang=/^ar/i.test(navigator.language||'')?'ar':'en'}
function $(i){return document.getElementById(i)}
function t(k,a,b){var s=(T[k]||[k,k])[lang=='ar'?1:0];return s.replace('{a}',a).replace('{b}',b)}
function el(tag,cls,text){var e=document.createElement(tag);if(cls)e.className=cls;if(text!=null)e.textContent=text;return e}
function btn(text,fn,cls){var b=el('button',cls,text);b.type='button';b.onclick=function(){b.disabled=true;Promise.resolve(fn()).then(function(){b.disabled=false},function(){b.disabled=false})};return b}
function rate(b){var m=b*8/1e6;return'\u2066'+(m>=1?m.toFixed(1)+' Mbit/s':Math.round(m*1000)+' kbit/s')+'\u2069'}
function size(b){return'\u2066'+(b>=1e9?(b/1e9).toFixed(2)+' GB':b>=1e6?(b/1e6).toFixed(1)+' MB':Math.round(b/1e3)+' KB')+'\u2069'}
function dur(s){var m=Math.max(1,Math.ceil(s/60));return m<=90?t('dm',m):t('dh',Math.ceil(m/60))}
function addr(d){var e=el('div','addr');e.appendChild(el('span','','IP '+(d.ip||'-')));e.appendChild(el('span','','MAC '+d.mac));return e}
/* several fields in one window: resolves to {name:value}, 'no' for the red button, or null */
function askform(text,note,fields,o){return new Promise(function(done){var d=el('div','ask'),b=el('form','card'),inp={};d.setAttribute('role','dialog');d.setAttribute('aria-modal','true');d.setAttribute('aria-label',text);
 b.appendChild(el('strong','',text));if(note)b.appendChild(note);
 fields.forEach(function(f){var w=el('div'),l=el('label','',f.label),i=el(f.list?'select':'input');i.id='af_'+f.k;l.htmlFor=i.id;if(f.list)f.list.forEach(function(x){var p=el('option','',x[1]);p.value=x[0];i.appendChild(p)});else{i.value=f.value;i.maxLength=60;i.autocomplete='off';if(f.num){i.type='number';i.min=1;i.max=f.num;i.inputMode='numeric'}}w.appendChild(l);w.appendChild(i);b.appendChild(w);inp[f.k]=i;i.wrap=w});
 if(o.change){inp[o.change[0]].onchange=function(){o.change[1](inp)};o.change[1](inp)}
 function end(v){d.remove();document.removeEventListener('keydown',key);done(v)}function key(e){if(e.key=='Escape')end(null)}
 var r=el('div','acts');r.appendChild(el('button','main',o.ok));if(o.no)r.appendChild(btn(o.no,function(){end('no')},'bad'));r.appendChild(btn(o.later,function(){end(null)}));b.appendChild(r);
 b.onsubmit=function(e){e.preventDefault();var v={};for(var k in inp)v[k]=inp[k].value;end(v)};document.addEventListener('keydown',key);d.appendChild(b);document.body.appendChild(d);var first=inp[fields[0].k];first.focus();if(first.select)first.select()})}
function copyfrom(node,b){var r=document.createRange();r.selectNodeContents(node);var s=getSelection();s.removeAllRanges();s.addRange(r);if(document.execCommand('copy'))b.textContent=t('copied')}
/* question window inside the page: browsers can block their own pop-ups */
function ask(text,o){o=o||{};return new Promise(function(done){var d=el('div','ask'),b=el('form','card'),i,from=document.activeElement;d.setAttribute('role','dialog');d.setAttribute('aria-modal','true');d.setAttribute('aria-label',text);
 b.appendChild(el('p','',text));
 if(o.list){i=el('select');o.list.forEach(function(x){var p=el('option','',x[1]);p.value=x[0];i.appendChild(p)})}else if('value' in o){i=el('input');i.value=o.value==null?'':o.value;i.maxLength=60;i.autocomplete='off'}
 if(i){i.setAttribute('aria-label',text);b.appendChild(i)}
 function end(v){d.remove();document.removeEventListener('keydown',key);if(from&&from.focus)from.focus();done(v)}
 function key(e){if(e.key=='Escape')end(null)}
 var r=el('div','acts'),y=el('button','main',o.ok||t('okb'));r.appendChild(y);r.appendChild(btn(t('cancel'),function(){end(null)}));b.appendChild(r);
 b.onsubmit=function(e){e.preventDefault();end(i?i.value:true)};document.addEventListener('keydown',key);d.appendChild(b);document.body.appendChild(d);(i||y).focus();if(i&&i.select)i.select()})}
function paint(){document.documentElement.lang=lang;document.documentElement.dir=lang=='ar'?'rtl':'ltr';
 document.querySelectorAll('[data-t]').forEach(function(e){e.textContent=t(e.dataset.t)});$('lang').textContent=lang=='ar'?'English':'العربية'}
function api(o){return fetch('/cgi-bin/api',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(o),credentials:'same-origin'}).then(function(r){return r.json()}).catch(function(){return{error:'net'}})}
function ago(last,now){var s=Math.max(0,now-last);if(s<3600)return t('mins',Math.max(1,Math.round(s/60)));if(s<172800)return t('hours',Math.round(s/3600));return t('days',Math.round(s/86400))}
window.addEventListener('DOMContentLoaded',function(){$('lang').onclick=function(){lang=lang=='ar'?'en':'ar';try{localStorage.setItem('wglang',lang)}catch(e){}paint();if(window.draw)draw()};paint();boot()});
var T={
 net:['No answer from the router. Check that you are on the Wi-Fi, then try again.','لا يوجد رد من الراوتر. تأكد أنك متصل بالواي فاي ثم حاول مرة أخرى.'],
 mins:['{a} min ago','قبل {a} دقيقة'],hours:['{a} h ago','قبل {a} ساعة'],days:['{a} days ago','قبل {a} يوم'],
 online:['Online now','متصل الآن'],idle:['Idle','خامل'],device:['Device','جهاز'],wait:['Too many wrong tries. Wait 15 minutes, then try again.','محاولات خاطئة كثيرة. انتظر 15 دقيقة ثم حاول مرة أخرى.'],
 rename:['Rename','تغيير الاسم'],signout:['Sign out','تسجيل خروج'],remove:['Remove','حذف'],newname:['New name','الاسم الجديد'],bad:['That did not work. Reload the page and try again.','لم تنجح العملية. أعد تحميل الصفحة وحاول مرة أخرى.'],
 /* portal */
 title:['Wi-Fi sign in','تسجيل الدخول إلى الواي فاي'],enter:['Enter your personal code to use the internet.','أدخل رمزك الشخصي لاستخدام الإنترنت.'],code:['Your code','رمزك'],go:['Connect','اتصال'],
 wrong:['That code is not correct. Check it and try again.','الرمز غير صحيح. تأكد منه وحاول مرة أخرى.'],paused:['This code is paused. Ask the person who gave it to you.','هذا الرمز متوقف. راجع الشخص الذي أعطاك إياه.'],
 unknown:['The router cannot recognise this device. Turn Wi-Fi off and on, then try again.','لم يتعرف الراوتر على هذا الجهاز. أطفئ الواي فاي وشغّله ثم حاول مرة أخرى.'],signin:['Enter your code first.','أدخل رمزك أولاً.'],
 hello:['You are online, {a}','أنت متصل، {a}'],always:['This device is always allowed. No code needed.','هذا الجهاز مسموح دائماً ولا يحتاج إلى رمز.'],
 full:['Your code is in use on {a} devices','رمزك مستخدم على {a} من الأجهزة'],fullhelp:['Sign out one device below to use this one.','سجّل خروج أحد الأجهزة أدناه لتستخدم هذا الجهاز.'],
 count:['{a} of {b} places in use','{a} من {b} أماكن مستخدمة'],yours:['Your devices','أجهزتك'],self:['this device','هذا الجهاز'],
 change:['Change my code','تغيير رمزي'],changeask:['Get a new code? The old code stops working and all your other devices are signed out.','هل تريد رمزاً جديداً؟ سيتوقف الرمز القديم ويُسجَّل خروج كل أجهزتك الأخرى.'],
 newis:['Your new code. Write it down:','رمزك الجديد، احفظه:'],
 tip:['Tired of typing your code? On iPhone open Settings > Wi-Fi > (i) > Private Wi-Fi Address and choose Fixed. On Android open this Wi-Fi network\'s settings > Privacy and choose the phone or device MAC.','هل تتعب من كتابة الرمز؟ في الآيفون افتح الإعدادات > Wi-Fi > (i) > عنوان Wi-Fi الخاص واختر «ثابت». في الأندرويد افتح إعدادات هذه الشبكة > الخصوصية واختر عنوان MAC الخاص بالهاتف.'],
 gh:['Just visiting?','زائر فقط؟'],gb:['Continue as guest','الدخول كضيف'],gp:['Internet for {a}. No code needed.','إنترنت لمدة {a} بدون رمز.'],gused:['You already used your guest time. You can be a guest again in {a}.','لقد استخدمت وقت الضيف. يمكنك الدخول كضيف مرة أخرى بعد {a}.'],gfull:['All guest places are in use. Try again later.','كل أماكن الضيوف مستخدمة. حاول لاحقاً.'],gon:['You are online as a guest','أنت متصل كضيف'],gleft:['{a} left. To stay longer, ask for a code at http://my.wifi','بقي {a}. للبقاء مدة أطول اطلب رمزاً من http://my.wifi'],dm:['{a} minutes','{a} دقيقة'],dh:['{a} hours','{a} ساعة'],
 useh:['Using the internet now','من يستخدم الإنترنت الآن'],usep:['Busiest first. Updates every 5 seconds while open.','الأكثر استخداماً أولاً. يتحدث كل 5 ثوانٍ ما دام مفتوحاً.'],show:['Show','إظهار'],stop:['Hide','إخفاء'],measuring:['Measuring...','جارٍ القياس...'],nouse:['No one is using the internet right now.','لا أحد يستخدم الإنترنت الآن.'],alltot:['All devices: {a} down, {b} up','كل الأجهزة: {a} تنزيل، {b} رفع'],dn:['Download','تنزيل'],upl:['Upload','رفع'],sofar:['Used so far: {a}','المستخدم حتى الآن: {a}'],guestk:['Guest','ضيف'],alwaysk:['Always allowed','مسموح دائماً'],nonek:['No code','بدون رمز'],
 guestsh:['Guests now','الضيوف الآن'],noguests:['No guests.','لا يوجد ضيوف.'],left:['{a} left','بقي {a}'],endg:['End','إنهاء'],makep:['Give a code','إعطاء رمز'],gset:['Guest settings','إعدادات الضيوف'],gallow:['Allow guests','السماح بالضيوف'],gmin:['Minutes per visit (5 to 1440)','الدقائق لكل زيارة (5 إلى 1440)'],gwait:['Hours before the same device can be a guest again (0 to 720)','الساعات قبل أن يعود نفس الجهاز كضيف (0 إلى 720)'],gmax:['Most guests at the same time (1 to 50)','أقصى عدد ضيوف في نفس الوقت (1 إلى 50)'],savep:['Save','حفظ'],saved:['Saved.','تم الحفظ.'],gnum:['Check the numbers in the guest settings.','تحقق من الأرقام في إعدادات الضيوف.'],
 askh:['No code yet?','ليس لديك رمز؟'],askp:['Write your name and ask. Keep this page open until you get an answer.','اكتب اسمك واطلب رمزاً. أبقِ هذه الصفحة مفتوحة حتى يصلك الرد.'],yname:['Your name','اسمك'],askb:['Ask for a code','اطلب رمزاً'],waitingp:['Your request was sent. Keep this page open. It moves on by itself when you are accepted.','تم إرسال طلبك. أبقِ هذه الصفحة مفتوحة، وستنتقل تلقائياً عند قبولك.'],refused:['Your request was not accepted. Speak to the person who runs this Wi-Fi.','لم يُقبل طلبك. راجع المسؤول عن هذه الشبكة.'],
 freshh:['You are accepted, {a}. This is your code:','تم قبولك، {a}. هذا رمزك:'],freshp:['Save it now. Take a screenshot or write it down. You need it for your other devices, or if this one asks again.','احفظه الآن. التقط صورة للشاشة أو اكتبه. ستحتاجه لأجهزتك الأخرى أو إذا طُلب منك مرة أخرى.'],savedb:['I saved it, continue','حفظته، متابعة'],
 reqh:['New person on the Wi-Fi','شخص جديد على الواي فاي'],reqs:['Waiting for your answer','بانتظار ردك'],wrote:['They wrote: {a}','كتب: {a}'],nowrote:['They did not write a name','لم يكتب اسماً'],answer:['Answer','رد'],accept:['Accept','قبول'],refuse:['Refuse','رفض'],later:['Later','لاحقاً'],newperson:['New person','شخص جديد'],belongs:['This device belongs to','هذا الجهاز يعود إلى'],gone:['That request is already answered or has expired.','تم الرد على هذا الطلب أو انتهت مدته.'],
 okb:['OK','موافق'],cancel:['Cancel','إلغاء'],
 assign:['Give to a person','إضافة إلى شخص'],who:['Whose device is it?','لمن هذا الجهاز؟'],hide:['Hide','إخفاء'],unhide:['Show hidden ({a})','إظهار المخفي ({a})'],waithelp:['No internet until they enter a code or you allow them. A device that has left can stay here for up to 12 hours.','لا إنترنت لها حتى يُدخل رمز أو تسمح لها. قد يبقى الجهاز الذي غادر هنا حتى 12 ساعة.'],
 addmac:['Add by MAC address','إضافة بعنوان MAC'],mac:['That is not a MAC address. Example: a4:5e:60:12:34:56','هذا ليس عنوان MAC. مثال: a4:5e:60:12:34:56'],macl:['MAC address','عنوان MAC'],dname:['Device name','اسم الجهاز'],nopeople:['Create a code for the person first.','أنشئ رمزاً للشخص أولاً.'],
 cont:['Continue to the internet','متابعة إلى الإنترنت'],
 useit:['Use this device','استخدم هذا الجهاز'],
 /* admin */
 atitle:['Wi-Fi codes','رموز الواي فاي'],user:['Username','اسم المستخدم'],pass:['Password','كلمة المرور'],login:['Sign in','دخول'],alogout:['Sign out','خروج'],
 awrong:['Wrong username or password.','اسم المستخدم أو كلمة المرور غير صحيحة.'],must:['Choose your own password to continue.','اختر كلمة مرور خاصة بك للمتابعة.'],oldpass:['Current password','كلمة المرور الحالية'],newpass:['New password (8 or more characters)','كلمة المرور الجديدة (8 أحرف أو أكثر)'],
 savepass:['Save password','حفظ كلمة المرور'],changepass:['Change my password','تغيير كلمة مروري'],passok:['Password changed.','تم تغيير كلمة المرور.'],
 make:['New code','رمز جديد'],pname:['Person\'s name','اسم الشخص'],limit:['Devices at the same time','عدد الأجهزة في نفس الوقت'],own:['Choose the code yourself (optional)','اختر الرمز بنفسك (اختياري)'],create:['Create code','إنشاء الرمز'],
 madefor:['Code for {a}, {b} devices at the same time','رمز {a}، {b} أجهزة في نفس الوقت'],copy:['Copy','نسخ'],copied:['Copied','تم النسخ'],
 people:['People','الأشخاص'],search:['Search by name or code','بحث بالاسم أو الرمز'],none:['No codes yet. Create the first one above.','لا توجد رموز بعد. أنشئ أول رمز أعلاه.'],nomatch:['No match.','لا توجد نتائج.'],
 using:['{a} of {b} online','{a} من {b} متصل'],by:['Added by {a}','أضافه {a}'],pausedtag:['Paused','متوقف'],nodev:['No devices yet','لا توجد أجهزة بعد'],
 pause:['Pause','إيقاف'],resume:['Resume','تشغيل'],setlimit:['Change limit','تغيير العدد'],replace:['Replace code','استبدال الرمز'],del:['Delete','حذف'],showdev:['Devices ({a})','الأجهزة ({a})'],
 delask:['Delete the code for {a}? All their devices are cut off.','حذف رمز {a}؟ ستنقطع كل أجهزته.'],repask:['Give {a} a new code? The old one stops working and their devices must sign in again.','إعطاء {a} رمزاً جديداً؟ سيتوقف القديم ويجب أن تسجل أجهزته الدخول من جديد.'],
 subs:['Sub-admins','المشرفون'],addsub:['Add sub-admin','إضافة مشرف'],maxper:['Most devices per code','أقصى عدد أجهزة لكل رمز'],firstpass:['First password (8 or more characters)','كلمة المرور الأولى (8 أحرف أو أكثر)'],subsmax:['Up to {a} devices per code','حتى {a} أجهزة لكل رمز'],resetpass:['Reset password','إعادة تعيين كلمة المرور'],
 subdel:['Remove {a}? Codes they made keep working.','حذف {a}؟ الرموز التي أنشأها تبقى تعمل.'],
 alwaysh:['Always allowed','مسموح دائماً'],alwayshelp:['For TVs, printers, access points and your servers. They never need a code.','للتلفزيونات والطابعات ونقاط الوصول والخوادم. لا تحتاج إلى رمز أبداً.'],waiting:['Connected without a code','متصل بدون رمز'],allow:['Always allow','السماح دائماً'],
 name:['Type a name.','اكتب الاسم.'],elimit:['Choose a smaller number of devices.','اختر عدداً أقل من الأجهزة.'],codeshort:['The code needs 6 to 32 English letters or numbers.','يجب أن يكون الرمز من 6 إلى 32 حرفاً إنجليزياً أو رقماً.'],codeused:['Someone already has that code.','هذا الرمز مستخدم لشخص آخر.'],
 username:['Username: 3 to 30 English letters or numbers.','اسم المستخدم: من 3 إلى 30 حرفاً إنجليزياً أو رقماً.'],userused:['That username is taken.','اسم المستخدم موجود مسبقاً.'],short:['The password needs 8 or more characters.','يجب أن تكون كلمة المرور 8 أحرف أو أكثر.'],many:['The list is full (500 codes). Delete unused ones first.','القائمة ممتلئة (500 رمز). احذف غير المستخدم أولاً.'],denied:['Only the owner can do that.','هذا للمالك فقط.'],refresh:['Refresh','تحديث']
};
