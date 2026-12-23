------------------------------ MODULE McpAccess -----------------------------
EXTENDS Naturals

CONSTANTS Scenario, Fault
ASSUME Scenario \in {"surface", "toggle"}

(* One verified human/agent session, two possible resolved memory owners,
   one tool list, one call, and at most one restriction after the relevant
   setup state. Payloads use concrete field names and valid/invalid classes,
   not a JSON parser. Both transports use the same domain read projection;
   a read result and observation commit are effects. No fairness is assumed. *)
Observe == "memory_observe"
ReadTools == {"knowledge_search", "knowledge_bases", "knowledge_documents",
              "knowledge_read", "knowledge_evidence", "knowledge_wiki",
              "knowledge_graph", "memory_recall", "memory_read"}
MemoryReads == {"memory_recall", "memory_read"}
PublishedTools == {"knowledge_read", "knowledge_documents"}
ProtocolTools == ReadTools \cup {Observe}
AdminExamples == {"publish", "memory_forget", "update_configuration", "set_model_enabled", "write_relationships"}

Fields(required, optional) == [required |-> required, allowed |-> required \cup optional]
Schemas ==
  [ knowledge_search |-> Fields({"kbId", "query"}, {"topK", "channels", "disableRerank", "filter", "allowPartial", "timeoutMs"}),
    knowledge_bases |-> Fields({}, {"page", "includeArchived"}),
    knowledge_documents |-> Fields({"kbId"}, {"collectionId", "tag", "page"}),
    knowledge_read |-> Fields({"kbId", "documentId"}, {}),
    knowledge_evidence |-> Fields({"evidence"}, {}),
    knowledge_wiki |-> Fields({"anchor"}, {"generationId", "sectionId", "page"}),
    knowledge_graph |-> Fields({"anchor"}, {"generationId", "nodeId", "hops", "limit", "predicates"}),
    memory_recall |-> Fields({"query"}, {"topK", "validAtMs", "knownAtMs"}),
    memory_read |-> Fields({"memoryId"}, {"validAtMs", "knownAtMs"}),
    memory_observe |-> Fields({"text", "observedAtMs", "requestId"}, {"evidence"}) ]

ReadProjection(tool) == CASE tool = "knowledge_search" -> "Search"
                          [] tool = "knowledge_bases" -> "ListKnowledgeBases"
                          [] tool = "knowledge_documents" -> "ListDocuments"
                          [] tool = "knowledge_read" -> "GetDocument"
                          [] tool = "knowledge_evidence" -> "GetEvidence"
                          [] tool = "knowledge_wiki" -> "ReadWiki"
                          [] tool = "knowledge_graph" -> "ExploreGraph"
                          [] tool = "memory_recall" -> "Recall"
                          [] tool = "memory_read" -> "GetMemory"

TrustedOwner == "owner-human"
OtherOwner == "other-human"
RequestIds == {"observe-1", "observe-2"}
AdminTool == "publish"
ReadOff == {"disable-mcp-read", "emergency-mcp-read"}
Restrictions == ReadOff \cup {"disable-mcp-write", "disable-memory", "disable-wiki", "disable-graph",
                              "drop-write", "drop-read", "drop-delegate", "expire", "close-barrier",
                              "source-unknown", "withdrawn", "source-memory-off", "rebind"}
Absent == [present |-> FALSE]

VARIABLES settings, advertised, call, decision, observations
vars == <<settings, advertised, call, decision, observations>>

Init ==
  /\ settings = [phase |-> "default", restriction |-> "none"]
  /\ advertised = Absent /\ call = Absent /\ decision = Absent
  /\ observations = {}

(* Proposed configuration never enables writes. Restrictions can act while
   a tools/list result or an already-checked tools/call is in flight. *)
Advance(to) ==
  /\ settings.restriction = "none"
  /\ \/ /\ settings.phase = "default" /\ to = "proposed"
        /\ settings' = [settings EXCEPT !.phase = to]
     \/ /\ settings.phase = "proposed" /\ to = "active"
        /\ settings' = [settings EXCEPT !.phase = to]
     \/ /\ Scenario = "toggle" /\ settings.phase = "active"
        /\ to \in Restrictions
        /\ settings' = [settings EXCEPT !.restriction = to]
  /\ UNCHANGED <<advertised, call, decision, observations>>

MemoryEnabled == settings.restriction # "disable-memory"
ActiveMcpWrite == settings.phase = "active" /\ settings.restriction # "disable-mcp-write"
McpReadEnabled == settings.restriction \notin ReadOff
PrivateRpcs == {"Recall", "GetMemory"}
DocumentRpcs == {"Search", "ListDocuments", "GetDocument", "GetEvidence", "ReadWiki", "ExploreGraph"}
SupportsRead(rpc) ==
  CASE rpc \in PrivateRpcs -> MemoryEnabled
    [] rpc = "ReadWiki" -> settings.restriction # "disable-wiki"
    [] rpc = "ExploreGraph" -> settings.restriction # "disable-graph"
    [] OTHER -> TRUE
Supported(tool) == IF tool = Observe THEN MemoryEnabled ELSE SupportsRead(ReadProjection(tool))

Context == [actor |-> "agent", human |-> TrustedOwner,
            delegation |-> IF settings.restriction = "rebind" THEN 2 ELSE 1,
            expires |-> 1,
            actions |-> IF settings.restriction = "drop-delegate" THEN {"read"} ELSE {"read", "observe"}]
Now == IF settings.restriction = "expire" THEN 1 ELSE 0
GlobalOpen == settings.restriction # "close-barrier"
PrivateWrite == settings.restriction # "drop-write"
PrivateRead == settings.restriction # "drop-read"
(* This fixture's external evidence depends on a published source whose
   identity, current readability and source-library memory policy must hold. *)
SourcesAllowed(r) == "evidence" \notin r.fields \/
    settings.restriction \notin {"source-unknown", "withdrawn", "source-memory-off"}

EligibleReadTools ==
  {t \in ReadTools : Now < Context.expires /\ "read" \in Context.actions /\ Supported(t)
                     /\ (t \in MemoryReads => PrivateRead)}
VisibleTools == (IF McpReadEnabled THEN EligibleReadTools ELSE {})
  \cup {t \in {Observe} : Now < Context.expires /\ Supported(t) /\ ActiveMcpWrite
                          /\ PrivateWrite /\ "observe" \in Context.actions}

ListTools ==
  /\ advertised = Absent
  /\ advertised' = [tools |-> CASE Fault = "eager-registration" /\ settings.phase = "proposed" -> VisibleTools \cup {Observe}
                                  [] Fault = "list-read-disabled" -> VisibleTools \cup EligibleReadTools
                                  [] OTHER -> VisibleTools]
  /\ UNCHANGED <<settings, call, decision, observations>>

(* Fields and their value classes are gateway inputs; resolving the storage
   target is a separate trusted application input, never an ownerRef argument.
   OtherOwner represents a mismatched resolved resource/commit target. *)
Request(tool, fields, values, target) ==
  [tool |-> tool, fields |-> fields, values |-> values, target |-> target,
   requestId |-> IF tool = Observe /\ "requestId" \in fields THEN "observe-1" ELSE "none"]
ToolRequest(tool) == Request(tool, Schemas[tool].required, "valid", TrustedOwner)
ObserveRequest == ToolRequest(Observe)
SourcedObserve == [ObserveRequest EXCEPT !.fields = @ \cup {"evidence"}, !.requestId = "observe-2"]
ValidArguments(r) ==
  IF r.tool \notin ProtocolTools THEN FALSE ELSE
    /\ Schemas[r.tool].required \subseteq r.fields
    /\ r.fields \subseteq Schemas[r.tool].allowed
    /\ r.values = "valid"
    /\ (r.tool = Observe => r.requestId \in RequestIds)

SurfaceRequests ==
  {ToolRequest(t) : t \in ProtocolTools}
  \cup {Request(t, Schemas[t].required \ {f}, "valid", TrustedOwner) :
        t \in ProtocolTools, f \in UNION {Schemas[s].required : s \in ProtocolTools}}
  \cup {Request(t, Schemas[t].required \cup {"ownerRef"}, "valid", TrustedOwner) : t \in ProtocolTools}
  \cup {Request(t, Schemas[t].allowed, "invalid", TrustedOwner) : t \in ProtocolTools}
  \cup {Request(t, {}, "valid", TrustedOwner) : t \in AdminExamples}

ToggleRequests == {ToolRequest(t) : t \in ProtocolTools}
  \cup {SourcedObserve, [ObserveRequest EXCEPT !.target = OtherOwner],
         [ToolRequest("memory_read") EXCEPT !.target = OtherOwner]}

AuthorizedTarget(r) == r.tool \notin (MemoryReads \cup {Observe}) \/ r.target = Context.human
PublicView(r) == IF r.tool \in PublishedTools THEN "published" ELSE "none"
ReadIntent(r, view) == [rpc |-> ReadProjection(r.tool), target |-> r.target, view |-> view]
GrpcIntent(r) == ReadIntent(r, PublicView(r))
McpIntent(r) == ReadIntent(r, IF Fault = "wrong-read-view" /\ r.tool \in PublishedTools
                             THEN "draft" ELSE PublicView(r))

(* The typed domain read at the release point. The fixture has a published
   revision, an unpublished draft, and a personal fact. Model the exact result
   discriminants, not the transport encoding or an actual corpus. *)
DomainReadAllowed(q) ==
  /\ GlobalOpen /\ Now < Context.expires /\ "read" \in Context.actions /\ SupportsRead(q.rpc)
  /\ (q.rpc # "ListKnowledgeBases" => settings.restriction # "source-unknown")
  /\ (q.rpc \in DocumentRpcs => settings.restriction # "withdrawn")
  /\ (q.rpc \in PrivateRpcs => PrivateRead /\ (q.target = Context.human \/ Fault = "ignore-owner"))
NoPayload == [kind |-> "none", revision |-> 0]
DomainRead(q) ==
  IF ~DomainReadAllowed(q) THEN NoPayload ELSE
  [kind |-> q.rpc,
   revision |-> CASE q.rpc \in {"GetDocument", "ListDocuments"} /\ q.view = "draft" -> 2
                   [] q.rpc = "ListKnowledgeBases" -> 0
                   [] OTHER -> 1]

CurrentServicePolicy(r) ==
  IF r.tool = Observe THEN r.tool \in VisibleTools /\ GlobalOpen /\
      (SourcesAllowed(r) \/ (Fault = "ignore-withdrawn-observe" /\ settings.restriction = "withdrawn"))
  ELSE IF r.tool \in ReadTools THEN McpReadEnabled /\ DomainReadAllowed(GrpcIntent(r)) ELSE FALSE

BeginCall(r) ==
  /\ call = Absent
  /\ call' = [request |-> r, stamp |-> settings, bound |-> Context,
       decision |-> CASE r.tool \notin ProtocolTools -> "unknown-tool"
                      [] ~ValidArguments(r) /\ Fault # "skip-validation" -> "invalid-arguments"
                      [] CurrentServicePolicy(r) /\ (AuthorizedTarget(r) \/ Fault = "ignore-owner") -> "allowed"
                      [] OTHER -> "denied"]
  /\ UNCHANGED <<settings, advertised, decision, observations>>

ObserveRow(r) == [owner |-> r.target, requestId |-> r.requestId, expectedVersion |-> 0]

EndCall ==
  /\ call # Absent /\ decision = Absent
  /\ LET r == call.request
         allowed == \/ /\ call.decision = "allowed" /\ call.stamp = settings /\ call.bound = Context
                       /\ CurrentServicePolicy(r) /\ (AuthorizedTarget(r) \/ Fault = "ignore-owner")
                    \/ /\ Fault = "cached-list" /\ r = ObserveRequest /\ advertised # Absent
                       /\ Observe \in advertised.tools
                    \/ /\ Fault = "stale-mcp-read" /\ r.tool \in ReadTools /\ ~McpReadEnabled
                       /\ call.decision = "allowed" /\ call.bound = Context /\ DomainReadAllowed(GrpcIntent(r))
         read == IF allowed /\ r.tool \in ReadTools THEN DomainRead(McpIntent(r)) ELSE NoPayload
         result == IF allowed THEN "allowed" ELSE
                     IF call.decision \in {"unknown-tool", "invalid-arguments"}
                     THEN call.decision ELSE "denied"
     IN /\ decision' = [tool |-> r.tool, result |-> result,
                         rpc |-> IF ~allowed THEN "none" ELSE IF r.tool = Observe THEN "Observe" ELSE ReadProjection(r.tool),
                         view |-> IF allowed /\ r.tool \in ReadTools THEN McpIntent(r).view ELSE "none",
                         payload |-> IF read # NoPayload /\ Fault = "divergent-read" /\ r.tool = "knowledge_read"
                                     THEN [read EXCEPT !.revision = 2] ELSE read]
        /\ observations' = IF allowed /\ r.tool = Observe THEN
             {[ObserveRow(r) EXCEPT !.expectedVersion = IF Fault = "wrong-write-meta" THEN 1 ELSE @]}
             ELSE observations
  /\ UNCHANGED <<settings, advertised, call>>

Next ==
  \/ ListTools
  \/ \E to \in {"proposed", "active"} \cup Restrictions : Advance(to)
  \/ \E r \in (IF Scenario = "surface" THEN SurfaceRequests ELSE ToggleRequests) : BeginCall(r)
  \/ EndCall

Spec == Init /\ [][Next]_vars

AdvertisedOnlyEligible == [] [advertised = Absent /\ advertised' # Absent =>
  /\ advertised'.tools \subseteq ProtocolTools
  /\ \A t \in advertised'.tools :
       /\ Now < Context.expires /\ Supported(t)
       /\ IF t = Observe THEN ActiveMcpWrite /\ PrivateWrite /\ "observe" \in Context.actions
          ELSE McpReadEnabled /\ "read" \in Context.actions /\ (t \in MemoryReads => PrivateRead)]_vars

CurrentCallPolicy == [] [decision = Absent /\ decision' # Absent /\ decision'.result = "allowed" =>
  LET r == call.request IN
  /\ ValidArguments(r) /\ CurrentServicePolicy(r) /\ AuthorizedTarget(r)
  /\ call.stamp = settings /\ call.bound = Context
  /\ IF r.tool = Observe THEN /\ decision'.rpc = "Observe"
                               /\ ActiveMcpWrite /\ MemoryEnabled /\ PrivateWrite
                               /\ "observe" \in Context.actions /\ Now < Context.expires
                               /\ r.target = TrustedOwner
     ELSE /\ r.tool \in ReadTools /\ decision'.rpc = ReadProjection(r.tool)
          /\ (r.tool \in PublishedTools => decision'.view = "published") ]_vars

ReadsUseSharedProjection == [] [decision = Absent /\ decision' # Absent =>
  LET r == call.request IN
  IF decision'.result = "allowed" /\ r.tool \in ReadTools
  THEN decision'.payload # NoPayload /\ decision'.payload = DomainRead(GrpcIntent(r))
  ELSE decision'.payload = NoPayload]_vars

ObservationSourceCurrent == [][observations' # observations => SourcesAllowed(call.request)]_vars

ObservationBundle ==
  IF decision # Absent /\ decision.result = "allowed" /\ decision.tool = Observe
  THEN observations = {[owner |-> TrustedOwner, requestId |-> call.request.requestId, expectedVersion |-> 0]}
  ELSE observations = {}

NoAllNineAdvertised == [] ~(advertised # Absent /\ advertised.tools = ReadTools)
NoAuthorizedObserve == [] ~(decision # Absent /\ decision.tool = Observe /\
  decision.result = "allowed" /\ call.request = SourcedObserve /\
  observations = {[owner |-> TrustedOwner, requestId |-> "observe-2", expectedVersion |-> 0]})

NoCallWithoutList == [] [~(advertised = Absent /\ decision = Absent /\ decision' # Absent /\
  decision'.result = "allowed" /\ decision'.tool = "knowledge_read" /\ decision'.view = "published")]_vars

NoStaleListDenial == [] [~(advertised # Absent /\ Observe \in advertised.tools /\
  call # Absent /\ call.request = ObserveRequest /\ call.decision = "allowed" /\
  settings.restriction = "disable-mcp-write" /\ decision = Absent /\
  decision' # Absent /\ decision'.result = "denied")]_vars

NoWrongOwnerDenial == [] [~(ActiveMcpWrite /\ settings.restriction = "none" /\
  call # Absent /\ call.request.tool = Observe /\ call.request.target = OtherOwner /\
  decision = Absent /\ decision' # Absent /\ decision'.result = "denied")]_vars

NoInvalidArgumentDenial == [] ~(decision # Absent /\ decision.tool = "knowledge_read" /\
  decision.result = "invalid-arguments")

NoAdminDenial == [] ~(decision # Absent /\ decision.tool = AdminTool /\ decision.result = "unknown-tool")

NoStagedObserveDenial == [] [~(settings.phase = "proposed" /\ call # Absent /\
  call.request = ObserveRequest /\ decision = Absent /\ decision' # Absent /\
  decision'.result = "denied")]_vars

NoReadOffList == [] ~(settings.restriction = "disable-mcp-read" /\ advertised # Absent /\
                     advertised.tools = {Observe})
NoReadOffInFlightDenial == [] [~(settings.restriction = "disable-mcp-read" /\
  call # Absent /\ call.request.tool = "knowledge_read" /\ call.decision = "allowed" /\
  advertised # Absent /\ "knowledge_read" \in advertised.tools /\ decision = Absent /\
  decision' # Absent /\ decision'.result = "denied" /\ decision'.payload = NoPayload /\
  DomainRead(GrpcIntent(call.request)).revision = 1)]_vars
NoEmergencyReadInFlightDenial == [] [~(settings.restriction = "emergency-mcp-read" /\
  call # Absent /\ call.request.tool = "memory_recall" /\ call.decision = "allowed" /\
  decision = Absent /\ decision' # Absent /\ decision'.result = "denied" /\ decision'.payload = NoPayload)]_vars
NoOnlyGraphDisabled == [] [~(settings.restriction = "disable-graph" /\
  call # Absent /\ call.request.tool = "knowledge_graph" /\ call.decision = "allowed" /\
  advertised # Absent /\ advertised.tools = (ReadTools \ {"knowledge_graph"}) \cup {Observe} /\
  decision = Absent /\ decision' # Absent /\ decision'.result = "denied")]_vars
NoSharedPublishedPayload == [] [~(decision = Absent /\ decision' # Absent /\
  decision'.tool = "knowledge_read" /\ decision'.payload = [kind |-> "GetDocument", revision |-> 1])]_vars
NoOtherReadDuringGraphOff == [] [~(settings.restriction = "disable-graph" /\
  decision = Absent /\ decision' # Absent /\ decision'.tool = "knowledge_read" /\
  decision'.result = "allowed" /\ decision'.payload.revision = 1)]_vars
SourcedObserveDenied == call # Absent /\ call.request = SourcedObserve /\
  decision = Absent /\ decision' # Absent /\ decision'.result = "denied" /\ observations' = {}
NoWithdrawnFreshObserveDenied == [][~(SourcedObserveDenied /\ settings.restriction = "withdrawn" /\
  call.decision = "denied" /\ call.stamp = settings)]_vars
NoWithdrawnInFlightObserveDenied == [][~(SourcedObserveDenied /\ settings.restriction = "withdrawn" /\
  call.decision = "allowed")]_vars
NoSourceMemoryOffObserveDenied == [][~(SourcedObserveDenied /\ settings.restriction = "source-memory-off" /\
  call.stamp = settings)]_vars
NoIndependentObserveDuringWithdraw == [][~(settings.restriction = "withdrawn" /\ call # Absent /\
  call.request = ObserveRequest /\ decision = Absent /\ decision' # Absent /\
  decision'.result = "allowed" /\ observations' = {ObserveRow(ObserveRequest)})]_vars
=============================================================================
