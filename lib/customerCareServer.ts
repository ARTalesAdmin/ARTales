import "server-only";
import {createAdminClient} from "@/lib/supabase/admin";
import {isInboxId} from "@/lib/inboxContract";
import {parseCareQueue,parseCareDetail,parseCareEvent,parseCareTaskForCase,type CareKind} from "@/lib/customerCareContract";
export async function listCustomerCare(actorId:string,offset:number,closed=false){
  const {data,error}=await createAdminClient().rpc("artales_list_customer_care_queue",{p_actor_id:actorId,p_offset:offset,p_closed:closed});
  if(error)throw new Error("Care queue unavailable");
  return parseCareQueue(data);
}
export async function readCustomerCare(actorId:string,taskId:string){
  if(!isInboxId(taskId))throw new Error("Invalid task");
  const {data,error}=await createAdminClient().rpc("artales_read_customer_care",{p_actor_id:actorId,p_task_id:taskId});
  if(error)throw new Error("Care task unavailable");
  return parseCareDetail(data,taskId);
}
export async function recordCustomerCare(params:{actorId:string;taskId:string;eventId:string;revision:number;kind:CareKind;reference:string|null;observedAt:string|null}){
  const {data,error}=await createAdminClient().rpc("artales_record_customer_care_event",{
    p_actor_id:params.actorId,p_task_id:params.taskId,p_event_id:params.eventId,p_expected_revision:params.revision,
    p_kind:params.kind,p_evidence_ref:params.reference,p_observed_at:params.observedAt});
  if(error)throw new Error("Care event not confirmed");
  return parseCareEvent(data,params.eventId,params.kind,params.revision);
}

export async function findCustomerCareTask(actorId:string,caseId:string){
  if(!isInboxId(caseId))throw new Error("Invalid correction case");
  const {data,error}=await createAdminClient().rpc("artales_find_customer_care_task",{p_actor_id:actorId,p_case_id:caseId});
  if(error)throw new Error("Care task unavailable");
  return parseCareTaskForCase(data);
}
