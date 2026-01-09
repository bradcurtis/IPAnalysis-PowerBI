// POWER QUERY M: SmallPairs (for Dataflow, matches OverlapAndIdenticalPairs structure)
let
    Source = AllNormalizedIPs,
    // Only ranges (not singles or CIDR)
    OnlyRanges = Table.SelectRows(Source, each [StartInt] <> null and [EndInt] <> null and [StartInt] <> [EndInt] and not Text.Contains([IP], "/")),
    // Calculate range size
    AddRangeSize = Table.AddColumn(OnlyRanges, "RangeSize", each [EndInt] - [StartInt] + 1, Int64.Type),
    // Filter to small ranges
    SmallRanges = Table.SelectRows(AddRangeSize, each [RangeSize] < 11),
    // Build output columns to match OverlapAndIdenticalPairs
    AddColumns = Table.AddColumn(SmallRanges, "PrimaryIP", each [IP]),
    AddColumns1 = Table.AddColumn(AddColumns, "Primary_StartInt", each [StartInt]),
    AddColumns2 = Table.AddColumn(AddColumns1, "Primary_EndInt", each [EndInt]),
    AddColumns3 = Table.AddColumn(AddColumns2, "Primary_ExportDate", each [ExportDate]),
    AddColumns4 = Table.AddColumn(AddColumns3, "Primary_Server", each [Server]),
    AddColumns5 = Table.AddColumn(AddColumns4, "Primary_Connector", each [Connector]),
    AddColumns6 = Table.AddColumn(AddColumns5, "Primary_SourceFile", each [SourceFile]),
    AddColumns7 = Table.AddColumn(AddColumns6, "Primary_SourceFileName", each [SourceFileName]),
    AddColumns8 = Table.AddColumn(AddColumns7, "Primary_LineNumber", each [LineNumber]),
    // Secondary columns as nulls
    AddColumns9 = Table.AddColumn(AddColumns8, "SecondaryIP", each null),
    AddColumns10 = Table.AddColumn(AddColumns9, "Secondary_StartInt", each null),
    AddColumns11 = Table.AddColumn(AddColumns10, "Secondary_EndInt", each null),
    AddColumns12 = Table.AddColumn(AddColumns11, "Secondary_ExportDate", each null),
    AddColumns13 = Table.AddColumn(AddColumns12, "Secondary_Server", each null),
    AddColumns14 = Table.AddColumn(AddColumns13, "Secondary_Connector", each null),
    AddColumns15 = Table.AddColumn(AddColumns14, "Secondary_SourceFile", each null),
    AddColumns16 = Table.AddColumn(AddColumns15, "Secondary_SourceFileName", each null),
    AddColumns17 = Table.AddColumn(AddColumns16, "Secondary_LineNumber", each null),
    // Add Relation column
    AddRelation = Table.AddColumn(AddColumns17, "Relation", each "SmallRange"),
    // Add link columns (optional, to match OverlapAndIdenticalPairs)
    AddPrimaryIP_Link = Table.AddColumn(AddRelation, "PrimaryIP_Link", each 
        let fileUrl = Text.Replace([Primary_SourceFile] & [Primary_SourceFileName], " ", "%20")
        in Text.Replace(fileUrl, "\\", "\\\\")
    ),
    AddSecondaryIP_Link = Table.AddColumn(AddPrimaryIP_Link, "SecondaryIP_Link", each null),
    // Select columns in the same order as OverlapAndIdenticalPairs
    Final = Table.SelectColumns(
        AddSecondaryIP_Link,
        {
            "PrimaryIP","Primary_StartInt","Primary_EndInt","Primary_ExportDate","Primary_Server","Primary_Connector","Primary_SourceFile","Primary_SourceFileName","Primary_LineNumber",
            "SecondaryIP","Secondary_StartInt","Secondary_EndInt","Secondary_ExportDate","Secondary_Server","Secondary_Connector","Secondary_SourceFile","Secondary_SourceFileName","Secondary_LineNumber",
            "Relation","PrimaryIP_Link","SecondaryIP_Link"
        }
    )
in
    Final