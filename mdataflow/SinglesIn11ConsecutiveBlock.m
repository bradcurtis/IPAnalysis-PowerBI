// POWER QUERY M: SinglesIn11ConsecutiveBlock (for Dataflow)
// This query expects AllNormalizedIPs as a dataflow entity in the same workspace
let
    // Ensure StartInt and EndInt are numbers
    Source = Table.TransformColumnTypes(AllNormalizedIPs, {{"StartInt", Int64.Type}, {"EndInt", Int64.Type}}),
    OnlySingles = Table.SelectRows(Source, each [StartInt] = [EndInt] and not Text.Contains([IP], "-") and not Text.Contains([IP], "/")),
    GroupedSingles = Table.Group(OnlySingles, {"ExportDate", "Server", "Connector"}, {"Rows", each _, type table}),
    MarkedGroupsSingles = Table.TransformColumns(
        GroupedSingles,
        {"Rows", (tbl) =>
            let
                ints = tbl[StartInt],
                intSet = List.Transform(ints, each Number.From(_)),
                intSetTable = Table.FromList(intSet, Splitter.SplitByNothing(), {"Int"}),
                intSetList = intSetTable[Int],
                intSetHash = List.Buffer(intSetList),
                FindSequences = List.Generate(
                    ()=> [i=0, seq=null],
                    each [i] < List.Count(intSetHash),
                    each [i=[i]+1, seq=null],
                    each
                        let n = intSetHash{[i]},
                            isStart = not List.Contains(intSetHash, n-1)
                        in if isStart then n else null
                ),
                SequenceStarts = List.RemoveNulls(FindSequences),
                SequenceBlocks = List.Transform(SequenceStarts, (start) =>
                    let
                        len = List.Count(List.Generate(()=>start, (x)=>List.Contains(intSetHash, x), (x)=>x+1)),
                        block = List.Generate(()=>start, (x)=>List.Contains(intSetHash, x), (x)=>x+1)
                    in [Start=start, Length=len, Block=block]
                ),
                LongBlocks = List.Select(SequenceBlocks, each _[Length] >= 11),
                AllBlockInts = List.Combine(List.Transform(LongBlocks, each _[Block])),
                AddBlockFlag = Table.AddColumn(tbl, "IsIn11ConsecutiveBlock", each List.Contains(AllBlockInts, Number.From([StartInt])), type logical)
            in AddBlockFlag
        }
    ),
    MarkedSingles = Table.Combine(MarkedGroupsSingles[Rows]),

    SinglesIn11ConsecutiveBlock = Table.SelectRows(MarkedSingles, each [IsIn11ConsecutiveBlock] = true),

    // Rename columns to match OverlapAndIdenticalPairs primary columns
    Renamed = Table.RenameColumns(SinglesIn11ConsecutiveBlock, {
        {"IP", "PrimaryIP"},
        {"StartInt", "Primary_StartInt"},
        {"EndInt", "Primary_EndInt"},
        {"ExportDate", "Primary_ExportDate"},
        {"Server", "Primary_Server"},
        {"Connector", "Primary_Connector"},
        {"SourceFile", "Primary_SourceFile"},
        {"SourceFileName", "Primary_SourceFileName"},
        {"LineNumber", "Primary_LineNumber"}
    }, MissingField.Ignore),

    // Add missing columns as nulls to match OverlapAndIdenticalPairs secondary columns
    AddSecondaryIP = Table.AddColumn(Renamed, "SecondaryIP", each null, type text),
    AddSecondary_StartInt = Table.AddColumn(AddSecondaryIP, "Secondary_StartInt", each null, Int64.Type),
    AddSecondary_EndInt = Table.AddColumn(AddSecondary_StartInt, "Secondary_EndInt", each null, Int64.Type),
    AddSecondary_ExportDate = Table.AddColumn(AddSecondary_EndInt, "Secondary_ExportDate", each null, type any),
    AddSecondary_Server = Table.AddColumn(AddSecondary_ExportDate, "Secondary_Server", each null, type text),
    AddSecondary_Connector = Table.AddColumn(AddSecondary_Server, "Secondary_Connector", each null, type text),
    AddSecondary_SourceFile = Table.AddColumn(AddSecondary_Connector, "Secondary_SourceFile", each null, type text),
    AddSecondary_SourceFileName = Table.AddColumn(AddSecondary_SourceFile, "Secondary_SourceFileName", each null, type text),
    AddSecondary_LineNumber = Table.AddColumn(AddSecondary_SourceFileName, "Secondary_LineNumber", each null, Int64.Type),

    // Add Relation column with value '11Block'
    AddRelation = Table.AddColumn(AddSecondary_LineNumber, "Relation", each "11Block", type text),

    // Add PrimaryIP_Link column (matches other queries)
    AddPrimaryIP_Link = Table.AddColumn(
        AddRelation,
        "PrimaryIP_Link",
        each 
            let fileUrl = Text.Replace([Primary_SourceFile] & [Primary_SourceFileName], " ", "%20")
            in Text.Replace(fileUrl, "\\", "\\\\"),
        type text
    ),

    // Add SecondaryIP_Link as null for structure consistency
    AddSecondaryIP_Link = Table.AddColumn(AddPrimaryIP_Link, "SecondaryIP_Link", each null, type text),

    // Select columns in the same order as OverlapAndIdenticalPairs
    Final = Table.SelectColumns(
        AddSecondaryIP_Link,
        {
            "PrimaryIP", "Primary_StartInt", "Primary_EndInt", "Primary_ExportDate", "Primary_Server", "Primary_Connector", "Primary_SourceFile", "Primary_SourceFileName", "Primary_LineNumber",
            "SecondaryIP", "Secondary_StartInt", "Secondary_EndInt", "Secondary_ExportDate", "Secondary_Server", "Secondary_Connector", "Secondary_SourceFile", "Secondary_SourceFileName", "Secondary_LineNumber",
            "Relation", "PrimaryIP_Link", "SecondaryIP_Link"
        },
        MissingField.Ignore
    )
in
    Final