// Disposable application smoke. Mock privileged modules before loading server adapters; never call a real database.
const assert=require('node:assert/strict');
const Module=require('node:module');
const path=require('node:path');
const original=Module._load;
let forbiddenCalls=0;
function forbidden(){forbiddenCalls++;throw new Error('Production authority must never be reached in isolated smoke');}
Module._load=function(name,...args){
  if(name==='server-only')return {};
  if(name==='@/lib/auth')return {getCurrentProfile:forbidden};
  if(name==='@/lib/supabase/admin')return {createAdminClient:forbidden};
  if(name==='@/lib/i18n/server')return {getCookieLocale:forbidden,resolveProfileLocale:forbidden};
  return original.call(this,name,...args);
};
// All privileged/auth dependencies are tripwires. No network or real environment used.
const payments=require(path.join(process.cwd(),'lib/manualQrPayments.ts'));
const review=require(path.join(process.cwd(),'lib/qrContractCheckoutServer.ts'));
Module._load=original;
(async()=>{
  assert.equal(payments.MANUAL_QR_PURCHASES_OPEN,false);
  process.env.ARTALES_QR_CZK_CENTS_PER_EUR='2517';
  for(const [kind,packages] of [['credit_topup',payments.CREDIT_TOPUP_PACKAGES],['support',payments.SUPPORT_PACKAGES]]){
    for(const pkg of packages)for(const locale of ['cs','en'])for(const country of ['CZ','DE']){
      const r=payments.resolveQrContractOffer({kind,packageCode:pkg.code,billingCountry:country,locale});
      assert.equal(r.ok,true);assert.equal(r.offer.amount_cents,country==='CZ'?Math.round(pkg.amountCents/100*2517):pkg.amountCents);
      assert.equal(r.offer.currency,country==='CZ'?'CZK':'EUR');assert.equal(r.offer.credit_amount,pkg.creditAmount??null);
    }
  }
  assert.equal(payments.resolveQrContractOffer({kind:'credit_topup',packageCode:'credit_5',billingCountry:'US',locale:'en'}).ok,false);
  const id='22222222-2222-4222-8222-222222222222';
  assert.deepEqual(await review.prepareQrContractReview({kind:'credit_topup',packageCode:'credit_5',billingCountry:'CZ',submissionKey:'test-key'}),{ok:false,reason:'purchases_closed'});
  assert.deepEqual(await review.readQrContractReview(id),{ok:false,reason:'purchases_closed'});
  assert.deepEqual(await review.confirmQrContractReview({reviewId:id,reviewDigest:'a'.repeat(64),termsAccepted:true,bindingConfirmed:true}),{ok:false,reason:'purchases_closed'});
  assert.equal(forbiddenCalls,0);
  console.log('PASS: 32 offer combinations and all three closed entry points, zero authority calls');
})().catch(err=>{console.error(err);process.exitCode=1;});
