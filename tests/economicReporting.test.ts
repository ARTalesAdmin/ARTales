import assert from "node:assert/strict";
import test from "node:test";
import { economicReportCsv, formatReportMoney, parseEconomicPeriod, parseEconomicReport, totalsByCurrency } from "../lib/economicReporting";
const period = { year: 2025, month: 1 };
const row = { evidence:"recorded_confirmation",provider:"manual_qr",currency:"EUR",billing_country:"DE",kind:"credit_topup",orders:"1",amount_minor:"500" };
const fixture = () => ({
  ok:true,version:1,year:2025,month:1,period_start:"2024-12-31T23:00:00+00:00",period_end_exclusive:"2025-01-31T23:00:00+00:00",cutoff_exclusive:"2025-01-31T23:00:00+00:00",
  timezone:"Europe/Prague",money_basis:"confirmation_recorded_at_not_bank_settlement",
  money:[row,{...row,amount_minor:"9007199254740993000",billing_country:"CZ"},
    {...row,currency:"CZK",amount_minor:"12500"},{...row,evidence:"legacy_assertion",amount_minor:"100"}],
  refund_basis:"manual_attestation_occurred_on_not_bank_reconciliation",
  refunds:[{currency:"CZK",events:"2",amount_minor:"1250"}],
  corrections:[{reason:"customer_withdrawal",outcome:"internal_corrected",cases:"1",reversed_at:"5"}],
  wallet:{opening_at:"5",closing_at:"20",positive_at:"20",negative_at:"5",scope:"all_at_ledger_including_legacy"},
  at_by_source:[{source:"purchase",entries:"1",positive_at:"20",negative_at:"0"},{source:"credit_spend",entries:"1",positive_at:"0",negative_at:"5"}],
  quality:{scope:"all_orders_current_state_unless_noted",legacy_payment_assertions_all_time:"1",legacy_missing_payment_date_all_time:"0",legacy_invalid_amount_all_time:"0",legacy_invalid_currency_all_time:"0",pending_qr_all_time:"1",refund_markers_all_time:"1",negative_wallets_at_cutoff:"0",unclassified_seller_or_environment_all_time:"3"},
  financial_values_unavailable:{bank_reconciled_receipts:null,bank_reconciled_refunds:null,costs:null,fees:null,payouts:null,tax_due:null,net_cash:null}
});
test("Prague default and explicit period validation",()=>{
  assert.deepEqual(parseEconomicPeriod(undefined,undefined,new Date("2025-12-31T23:30:00Z")),{year:2026,month:1});
  assert.deepEqual(parseEconomicPeriod("2025","all"),{year:2025,month:null});
  for (const v of ["0","13","1.5","01","",["1"],null]) assert.equal(parseEconomicPeriod("2025",v),null);
  assert.equal(parseEconomicPeriod(["2025"],"1"),null);
});
test("money sums retain exact integer precision, currencies and evidence",()=>{
  const report = parseEconomicReport(fixture(),period);
  const totals=totalsByCurrency(report);
  assert.equal(totals.length,3);
  assert.equal(totals.find(t=>t.evidence==="recorded_confirmation"&&t.currency==="EUR")?.amount_minor,"9007199254740993500");
  assert.equal(totals.find(t=>t.currency==="CZK")?.amount_minor,"12500");
  assert.equal(totals.find(t=>t.evidence==="legacy_assertion")?.amount_minor,"100");
  assert.equal(formatReportMoney("12500","CZK"),"125,00 CZK");
  assert.equal(formatReportMoney("100","JPY","en"),"100 JPY (minor units)");
});
test("reject malformed/incomplete reports and broken ledger reconciliation",()=>{
  for (const input of [null,{ok:false}, {...fixture(),version:2}, {...fixture(),month:2},
    {...fixture(),wallet:{...fixture().wallet,closing_at:"19"}},
    {...fixture(),refunds:[{currency:"USD",events:"1",amount_minor:"1"}]}, {...fixture(),corrections:[{reason:"fraud",outcome:"review_required",cases:"1",reversed_at:"5"}]}, {...fixture(),at_by_source:[]}, {...fixture(),money:[{...row,amount_minor:5}]},
    {...fixture(),financial_values_unavailable:{...fixture().financial_values_unavailable,fees:0}}])
    assert.throws(()=>parseEconomicReport(input,period),/invalid_report/);
});
test("CSV has exact values, unavailable markers, formula-safe labels and no unexpected fields",()=>{
  const raw={...fixture(),money:[{...row,provider:'=HYPERLINK("https://example.invalid")',amount_minor:"100",hidden_customer_id:"secret-id"}]};
  const csv=economicReportCsv(parseEconomicReport(raw,period));
  assert.ok(csv.startsWith("\uFEFF\"section\";\"metric\""));
  assert.ok(csv.includes("'=HYPERLINK("));
  assert.ok(csv.includes('"amount_minor";"recorded_confirmation";"EUR"'));
  assert.ok(csv.includes('"unavailable";"fees";"";"";"";"";"";"";""'));
  assert.ok(csv.includes('"closing_at";"";"";"";"";"";"20";""'));
  assert.ok(!csv.includes("secret-id"));
  assert.ok(csv.includes("confirmation_recorded_at_not_bank_settlement"));
  assert.ok(csv.includes('"refund";"amount_minor";"manual_attestation";"CZK";"";"";"";"1250";"2"'));
  assert.ok(csv.includes('"correction";"reversed_at";"internal_corrected";"";"";"";"customer_withdrawal";"5";"1"'));
  assert.ok(csv.includes('"money_total";"amount_minor";"recorded_confirmation";"EUR"'));
});
