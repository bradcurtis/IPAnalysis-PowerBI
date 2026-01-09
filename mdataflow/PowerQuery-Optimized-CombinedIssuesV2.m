// =============================================
// File: PowerQuery-Optimized-CombinedIssuesV2.m
// Purpose: Returns references to three key dataflow tables for lightweight combined issues analysis.
// Date: 2026-01-09
// Description:
//   - Exposes OverlapAndIdenticalPairs, SinglesIn11ConsecutiveBlock, and AllNormalizedIPs as outputs
//   - No additional logic or source loading
//   - Used for lightweight dataflow-only scenarios
// =============================================

let
    // Step 1: Reference OverlapAndIdenticalPairs table
    OverlapAndIdenticalPairs = OverlapAndIdenticalPairs,
    // Step 2: Reference SinglesIn11ConsecutiveBlock table
    SinglesIn11ConsecutiveBlock = SinglesIn11ConsecutiveBlock,
    // Step 3: Reference AllNormalizedIPs table
    AllNormalizedIPs = AllNormalizedIPs
in
    [
        OverlapAndIdenticalPairs = OverlapAndIdenticalPairs,
        SinglesIn11ConsecutiveBlock = SinglesIn11ConsecutiveBlock,
        AllNormalizedIPs = AllNormalizedIPs
    ]
