// =============================================
// File: SmallPairs.m
// Purpose: Extracts small IP ranges (<11 addresses) from AllNormalizedIPs and formats output to match OverlapAndIdenticalPairs structure.
// Date: 2026-01-09
// Description:
//   - Filters only IP ranges (excludes singles and CIDR)
//   - Calculates range size and selects ranges smaller than 11
//   - Adds primary columns and sets secondary columns to null
//   - Adds relation and link columns for documentation and review
//   - Output columns are ordered to match OverlapAndIdenticalPairs
// =============================================

// Step 1: Load source table containing normalized IPs
let
    Source = AllNormalizedIPs,
    // Step 2: Filter to only IP ranges (exclude singles and CIDR)
    OnlyRanges = Table.SelectRows(Source, each [StartInt] <> null and [EndInt] <> null and [StartInt] <> [EndInt] and not Text.Contains([IP], "/")),
    // Step 3: Calculate the size of each range
    AddRangeSize = Table.AddColumn(OnlyRanges, "RangeSize", each [EndInt] - [StartInt] + 1, Int64.Type),
    // Step 4: Filter to ranges smaller than 11 addresses
    SmallRanges = Table.SelectRows(AddRangeSize, each [RangeSize] < 11),
    // Step 5: Add primary output columns
    AddColumns = Table.AddColumn(SmallRanges, "PrimaryIP", each [IP]),
    AddColumns1 = Table.AddColumn(AddColumns, "Primary_StartInt", each [StartInt]),
    AddColumns2 = Table.AddColumn(AddColumns1, "Primary_EndInt", each [EndInt]),
    AddColumns3 = Table.AddColumn(AddColumns2, "Primary_ExportDate", each [ExportDate]),
    AddColumns4 = Table.AddColumn(AddColumns3, "Primary_Server", each [Server]),
    AddColumns5 = Table.AddColumn(AddColumns4, "Primary_Connector", each [Connector]),
    AddColumns6 = Table.AddColumn(AddColumns5, "Primary_SourceFile", each [SourceFile]),
    AddColumns7 = Table.AddColumn(AddColumns6, "Primary_SourceFileName", each [SourceFileName]),
    AddColumns8 = Table.AddColumn(AddColumns7, "Primary_LineNumber", each [LineNumber]),
    // Step 6: Add secondary columns as nulls for compatibility
    AddColumns9 = Table.AddColumn(AddColumns8, "SecondaryIP", each null),
    AddColumns10 = Table.AddColumn(AddColumns9, "Secondary_StartInt", each null),
    AddColumns11 = Table.AddColumn(AddColumns10, "Secondary_EndInt", each null),
    AddColumns12 = Table.AddColumn(AddColumns11, "Secondary_ExportDate", each null),
    AddColumns13 = Table.AddColumn(AddColumns12, "Secondary_Server", each null),
    AddColumns14 = Table.AddColumn(AddColumns13, "Secondary_Connector", each null),
    AddColumns15 = Table.AddColumn(AddColumns14, "Secondary_SourceFile", each null),
    AddColumns16 = Table.AddColumn(AddColumns15, "Secondary_SourceFileName", each null),
    AddColumns17 = Table.AddColumn(AddColumns16, "Secondary_LineNumber", each null),
    // Step 7: Add a 'Relation' column to label as 'SmallRange'
    AddRelation = Table.AddColumn(AddColumns17, "Relation", each "SmallRange"),
    // Step 8: Generate a link for the primary IP (optional)
    AddPrimaryIP_Link = Table.AddColumn(AddRelation, "PrimaryIP_Link", each 
        let fileUrl = Text.Replace([Primary_SourceFile] & [Primary_SourceFileName], " ", "%20")
        in Text.Replace(fileUrl, "\\", "\\\\")
    ),
    // Step 9: Set secondary link to null
    AddSecondaryIP_Link = Table.AddColumn(AddPrimaryIP_Link, "SecondaryIP_Link", each null),
    // Step 10: Select and order columns for output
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