const fs=require('fs');const {JSDOM}=require('jsdom');
const html=fs.readFileSync(require('path').join(__dirname,'..','index.html'),'utf8');
const errors=[];
const dom=new JSDOM(html,{url:'https://example.test/app/',runScripts:'dangerously',pretendToBeVisual:true,beforeParse(w){ if(process.env.SEED_LS){const seed=JSON.parse(process.env.SEED_LS);Object.entries(seed).forEach(([k,v])=>w.localStorage.setItem(k,v));}
 w.matchMedia=q=>({matches:false,media:q,addEventListener(){},removeEventListener(){},addListener(){},removeListener(){}});
 w.scrollTo=()=>{}; w.HTMLElement.prototype.scrollTo=function(){}; w.HTMLElement.prototype.scrollIntoView=function(){};
 w.HTMLCanvasElement.prototype.getContext=()=>({fillRect(){},drawImage(){},fillText(){},clearRect(){},beginPath(){},arc(){},fill(){},save(){},restore(){},translate(){},rotate(){},measureText:()=>({width:10})});
 w.HTMLCanvasElement.prototype.toDataURL=()=>'data:image/png;base64,AAAA';
 w.URL.createObjectURL=()=>'blob:test'; w.URL.revokeObjectURL=()=>{};
 w.confirm=()=>true; w.alert=()=>{}; w.print=()=>{};
 w.AudioContext=class{createOscillator(){return{connect(){},start(){},stop(){},frequency:{value:0}}}createGain(){return{connect(){},gain:{value:0}}}get destination(){return{}}};
}});
dom.window.addEventListener('error',e=>errors.push(String(e.error||e.message)));
const w=dom.window;
// expose lexical globals/functions for testing
const expose=`window.__T={get DATA(){return DATA},get OPS(){return OPS},get NEXT(){return NEXT},get CARTS(){return CARTS},get tenantId(){return tenantId},set tenantId(v){tenantId=v},get lang(){return lang},set lang(v){lang=v},get view(){return view},set view(v){view=v},
R,O,N,totalsFor,submitGuestOrder,setOrderState,togglePayment,renderDashboardView,renderAccountingView,renderOrdersView,renderPublicView,renderMenuView,renderQrView,renderEmployeesView,renderStockView,renderPlansView,renderProfileView,employeeBalance,employeeWarnings,docTotals,planById,operatingNet,cashNet,methodBreakdown,sumRecords,monthRecords,dashDay,dashPrevDate,saveTenant,saveOps,saveNext,loadTenant,loadOps,loadNext,seedOps,seedNext,go,render,filteredOrders,filteredStock,sourceName,supplierName,employeeName,PLANS,PERMS,ROLE_PERMS,DEMO_TODAY,planAllows,syncOrderAccounting,movementForm,stockForm,recordForm,toggleRecordStatus,aiAnswer,docTotals,renderPlansView,setPlansTab,confirmPlan,renderAiView,renderDailyPostView,dailyPostData,dailyPostHero,NAV,sortedCats,itemForm,categoryForm,printWindow,canAccessPlatformAdmin,guardPlatformAdmin,CURRENT_USER,recipeCost,deductRecipeStock,primeCost,effectiveVat,foodCostFor,summaryCards,cashClosing,purchaseById,purchaseNotesForm,purchaseCorrectionForm,applyPurchaseCorrection,parseRecipeIngredients,trashRecord,confirmTrashRecord};`;
const sc=w.document.createElement('script');sc.textContent=expose;w.document.body.appendChild(sc);
module.exports={dom,w,T:w.__T,errors};
if(require.main===module){const {T}=module.exports;console.log('tenants',Object.keys(T.DATA));console.log(JSON.stringify({crispy:T.DATA.crispy,ops:T.OPS,next:T.NEXT},null,2).slice(0,20000));console.log('errors',errors)}
