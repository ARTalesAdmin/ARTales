import {test} from "node:test";
import assert from "node:assert/strict";
import {parseMembershipPause,parseCaseMembershipPauses,parseMembershipPauseResult} from "../lib/membershipPauseContract";
const id="c5300000-0000-4000-8000-000000000001";
const p={id,case_id:id,entitlement_id:id,plan:"basic",original_start:"2026-01-01T00:00:00Z",original_end:"2026-01-31T00:00:00Z",
 paused_at:"2026-01-06T00:00:00Z",remaining_us:"2160000000000",resumed_at:null,effective_start:null,effective_end:null,cancelled_at:null};
test("membership pause keeps exact microseconds and rejects incomplete effective periods",()=>{
 assert.equal(parseMembershipPause(p).remainingUs,25*86400000000);
 assert.throws(()=>parseMembershipPause({...p,remaining_us:"0"}));
 assert.throws(()=>parseMembershipPause({...p,resumed_at:p.paused_at}));
 assert.equal(parseCaseMembershipPauses({ok:true,case_id:id,economic_closed:false,pauses:[p]},id).pauses.length,1);
 assert.equal(parseMembershipPauseResult({ok:true,code:"pause_recorded",pause:p},"pause_recorded",id,id).id,id);
 assert.throws(()=>parseMembershipPauseResult({ok:true,code:"resume_recorded",pause:p},"resume_recorded",id,id));
});

test("cancelled pause is terminal without pretending it was restored",()=>{
 assert.equal(parseMembershipPause({...p,cancelled_at:p.paused_at}).cancelledAt,p.paused_at);
 assert.throws(()=>parseMembershipPause({...p,cancelled_at:p.paused_at,resumed_at:p.paused_at,effective_start:p.paused_at,effective_end:p.original_end}));
});
