# IPAnalysis-PowerBI

This repository contains Power Query (M) and DAX scripts for advanced IP range analysis, overlap detection, and reporting in Power BI. The project is organized to support dataflows, local file testing, and server/connector comparisons for network and security analysis.

## Folder Overview

- **mdataflow/**: Power Query M scripts for use in Power BI Dataflows. These scripts normalize IPs, detect overlaps, identify identical matches, and flag special cases like small ranges and consecutive singles.
- **mcodetest/**: Power Query M scripts for local file testing and development. Includes optimized, minimal, and parametrized versions for performance and flexibility.
- **mcode/**: Additional Power Query M scripts for specialized analysis, duplicate detection, and server comparisons.
- **dax/**: DAX scripts for Power BI reporting, including logic for identifying missing entries between connector/server pairs.
- **dataflows/**, **docs/**, **scripts/**: Supporting files and documentation.

## Key Files Explained

### Dataflow Scripts (`mdataflow/`)
- **AllNormalizedIPs.m**: Normalizes IPs, ranges, and CIDR blocks into integer columns for analysis.
- **OverlapAndIdenticalPairs.m**: Detects overlapping IP ranges and identical matches across connectors.
- **SmallPairs.m**: Extracts small IP ranges (<11 addresses) for special handling.
- **SinglesIn11ConsecutiveBlock.m**: Flags single IPs that are part of a block of 11 or more consecutive addresses.
- **ConnectorServerMissingEntries.m**: Finds entries present in one connector/server but missing in another.
- **PowerQuery-Optimized-CombinedIssuesV2.m**: Returns references to key dataflow tables for lightweight combined issues analysis.

### Local Test Scripts (`mcodetest/`)
- **PowerQuery-LocalTest.m**: Optimized version for local file testing, reads from local folder for faster analysis.
- **PowerQuery-LocalTest-CombinedIssues.m**: Shows both consecutive singles and overlaps in one report.
- **PowerQuery-LocalTest-OverlapCount.m**: Counts overlaps per row without expanding all pairs.
- **PowerQuery-LocalTest-Summary.m**: Optimized summary of overlap pairs via bucketed self-join.
- **PowerQuery-LocalTest-Parametrized.m**: Parametrized local file test for flexible analysis.
- **PowerQuery-LocalTest-Overlaps.m**: Detects overlapping IP ranges using bucketed joins.
- **PowerQuery-LocalTest-OverlapDetails.m**: Separates identical matches from partial overlaps.
- **PowerQuery-LocalTest-Minimal.working.m**: Minimal version for local file testing, filters to one date+server.
- **PowerQuery-LocalTest-Minimal-Summary.m**: Produces per-connector counts and detects consecutive single-IP sequences.
- **PowerQuery-LocalTest-ConsecutiveSingles.m**: Shows actual sequences of consecutive single IPs for consolidation.
- **PowerQuery-LocalTest-BucketedJoin.m** / **PowerQuery-LocalTest-Bucketed.m**: Use bucketed self-join for performance.
- **PowerQuery-FastCIDR.m**: Fast CIDR parsing using a lookup table for block sizes.
- **PowerQuery-BitwiseTest.m**: Compares bitwise operations results and timing for IP parsing.

### Specialized Scripts (`mcode/`)
- **DuplicatesOnly.m**: Identifies duplicate entries in the main output table.
- **PowerQuery-IdenticalMatchesOnly.m**: Outputs only identical matches using sweep-line overlap detection.
- **PowerQuery-Optimized-CombinedIssues.m / v1 / setpoint1 / V2**: Variants for combined overlap and identical detection, supporting different environments and requirements.
- **PowerQuery-ServerComparison.m**: Compares IP ranges between two servers on a given date.
- **SingleIPsIn11ConsecutiveBlock.m**: Identifies single IPs in blocks of 11+ consecutive addresses.

### DAX Scripts (`dax/`)
- **ConnectorServerMissingEntries.dax**: DAX logic for identifying missing entries between connector/server pairs for reporting.

## Usage

- Use the scripts in `mdataflow/` for Power BI Dataflows and cloud refresh scenarios.
- Use the scripts in `mcodetest/` for local development, testing, and performance tuning.
- Refer to `mcode/` for specialized analysis and comparison tasks.
- Use DAX scripts in `dax/` for Power BI reporting and dashboard logic.

## Documentation

Each script contains detailed header and inline comments explaining its logic, parameters, and usage. Refer to the comments for implementation details and customization guidance.

---
For further details, see the inline comments in each file or contact the project maintainer.
