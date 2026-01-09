// =============================================
// File: PowerQuery-BitwiseTest.m
// Purpose: Compares bitwise operations results and timing for IP parsing, for local file testing in Power BI.
// Date: 2026-01-09
// Description:
//   - Loads test cases for CIDR blocks
//   - Implements helper functions for parsing
//   - Compares Power Query's bitwise approach
//   - Used for performance and correctness testing
// =============================================

// POWER QUERY BITWISE TEST
// Compare bitwise operations results and timing

let
  // Test cases
  TestData = #table(
    {"CIDR"},
    {
      {"10.217.225.128/26"},
      {"10.217.64.160/27"},
      {"10.217.128.224/27"},
      {"10.217.160.192/27"},
      {"192.168.1.0/24"},
      {"172.16.0.0/12"},
      {"10.0.0.0/8"}
    }
  ),

  // Helper functions
  IPv4ToInt = (ip as text) as number =>
    let
      parts = Text.Split(ip, "."),
      nums  = List.Transform(parts, each Number.FromText(_)),
      value = (((nums{0} * 256 + nums{1}) * 256 + nums{2}) * 256 + nums{3})
    in
      value,

  IntToIPv4 = (int as number) as text =>
    let
      octet1 = Number.IntegerDivide(int, 16777216),
      rem1 = Number.Mod(int, 16777216),
      octet2 = Number.IntegerDivide(rem1, 65536),
      rem2 = Number.Mod(rem1, 65536),
      octet3 = Number.IntegerDivide(rem2, 256),
      octet4 = Number.Mod(rem2, 256),
      result = Text.Combine({Text.From(octet1), Text.From(octet2), Text.From(octet3), Text.From(octet4)}, ".")
    in
      result,

  // Parse using bitwise operations (Power Query's approach)
  ParseBitwise = (cidr as text) as record =>
    let
      parts = Text.Split(cidr, "/"),
      baseIP = parts{0},
      prefixLen = Number.FromText(parts{1}),
      baseInt = IPv4ToInt(baseIP),
      mask = Number.BitwiseShiftLeft(4294967295, 32 - prefixLen),
      networkInt = Number.BitwiseAnd(baseInt, mask),
      broadcastInt = Number.BitwiseOr(networkInt, Number.BitwiseXor(mask, 4294967295)),
      result = [
        NetworkInt = networkInt,
        BroadcastInt = broadcastInt,
        NetworkIP = IntToIPv4(networkInt),
        BroadcastIP = IntToIPv4(broadcastInt),
        IPCount = broadcastInt - networkInt + 1
      ]
    in
      result,

  // Parse using arithmetic (alternative approach)
  PowersOf2 = {1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536, 131072, 262144, 524288, 1048576, 2097152, 4194304, 8388608, 16777216, 33554432, 67108864, 134217728, 268435456, 536870912, 1073741824, 2147483648, 4294967296},
  
  ParseArithmetic = (cidr as text) as record =>
    let
      parts = Text.Split(cidr, "/"),
      baseIP = parts{0},
      prefixLen = Number.FromText(parts{1}),
      baseInt = IPv4ToInt(baseIP),
      hostBits = 32 - prefixLen,
      blockSize = PowersOf2{hostBits},
      networkInt = Number.IntegerDivide(baseInt, blockSize) * blockSize,
      broadcastInt = networkInt + blockSize - 1,
      result = [
        NetworkInt = networkInt,
        BroadcastInt = broadcastInt,
        NetworkIP = IntToIPv4(networkInt),
        BroadcastIP = IntToIPv4(broadcastInt),
        IPCount = broadcastInt - networkInt + 1
      ]
    in
      result,

  // Add bitwise results
  WithBitwise = Table.AddColumn(TestData, "Bitwise", each ParseBitwise([CIDR])),

  // Expand bitwise results
  BitwiseExpanded = Table.ExpandRecordColumn(WithBitwise, "Bitwise", 
    {"NetworkInt", "BroadcastInt", "NetworkIP", "BroadcastIP", "IPCount"},
    {"Bitwise_NetworkInt", "Bitwise_BroadcastInt", "Bitwise_NetworkIP", "Bitwise_BroadcastIP", "Bitwise_IPCount"}
  ),

  // Add arithmetic results
  WithArithmetic = Table.AddColumn(BitwiseExpanded, "Arithmetic", each ParseArithmetic([CIDR])),

  // Expand arithmetic results
  ArithmeticExpanded = Table.ExpandRecordColumn(WithArithmetic, "Arithmetic",
    {"NetworkInt", "BroadcastInt", "NetworkIP", "BroadcastIP", "IPCount"},
    {"Arith_NetworkInt", "Arith_BroadcastInt", "Arith_NetworkIP", "Arith_BroadcastIP", "Arith_IPCount"}
  ),

  // Add comparison columns
  WithComparison = Table.AddColumn(
    Table.AddColumn(
      Table.AddColumn(
        ArithmeticExpanded,
        "NetworkMatch", each [Bitwise_NetworkInt] = [Arith_NetworkInt], type logical
      ),
      "BroadcastMatch", each [Bitwise_BroadcastInt] = [Arith_BroadcastInt], type logical
    ),
    "AllMatch", each [NetworkMatch] and [BroadcastMatch], type logical
  ),

  // Type the integer columns
  Typed = Table.TransformColumnTypes(WithComparison, {
    {"Bitwise_NetworkInt", Int64.Type},
    {"Bitwise_BroadcastInt", Int64.Type},
    {"Bitwise_IPCount", Int64.Type},
    {"Arith_NetworkInt", Int64.Type},
    {"Arith_BroadcastInt", Int64.Type},
    {"Arith_IPCount", Int64.Type}
  })

in
  Typed
