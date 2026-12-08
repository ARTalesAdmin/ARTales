export default function InboxUnreadCount({count,locale}:{count:number|null;locale:"cs"|"en"}){
  if(count===null||count<=0)return null;
  const label=locale==="cs"?`Nepřečtené zprávy: ${count}`:`Unread messages: ${count}`;
  return <span className="artales-inbox-unread-count" role="img" aria-label={label} title={label}>{count>99?"99+":count}</span>;
}
