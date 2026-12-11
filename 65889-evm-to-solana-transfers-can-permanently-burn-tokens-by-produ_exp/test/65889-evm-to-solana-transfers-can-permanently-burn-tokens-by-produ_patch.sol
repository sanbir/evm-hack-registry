// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SecuritizeBridge._bridgeDSTokensInternal
// rejects a Solana-bound _value above type(uint64).max before it publishes the Wormhole message
// and before it burns, the cap Securitize committed to in its response to Cyfrin. Everything else,
// including the Exploit and the attack it runs, is byte-for-byte the vulnerable file.
import "../patch/src/test/65889-evm-to-solana-transfers-can-permanently-burn-tokens-by-produ.sol";

// Patch verification for finding 65889 (EVM-to-Solana bridge burns a value Solana cannot decode).
// The control (the attack burns tokens with no Solana mint on the original code) is the PoC's own
// test, test/65889-evm-to-solana-transfers-can-permanently-burn-tokens-by-produ_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding65889PatchTest is Test {
    address constant SINK = address(0x000000000000000000000000000000000000dEaD);
    uint256 constant AMOUNT = uint256(type(uint64).max) + 1;

    /// Same attack, patched bridge: the bridge call reverts before publishMessage and burn,
    /// so the user keeps every token, nothing is burned and no payload is published.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        DSToken ds = e.ds();
        assertEq(ds.balanceOf(address(e)), AMOUNT, "setup: user holds u64 max + 1");

        vm.expectRevert(bytes("value exceeds Solana u64"));
        e.run();

        assertEq(ds.balanceOf(address(e)), AMOUNT, "user keeps the full balance");
        assertEq(ds.burned(), 0, "nothing burned");
        assertEq(ds.balanceOf(SINK), 0, "burn sink empty");
        assertEq(e.wormhole().sequence(), 0, "no Wormhole message published");
        assertEq(e.solana().minted(), 0, "nothing to mint");
        emit log_named_uint("user DS balance after blocked attack", ds.balanceOf(address(e)));
    }

    /// An honest in-range transfer still bridges: 1000 DS are burned on EVM and minted on Solana.
    function test_patched_smallTransferStillBridges() public {
        Exploit e = new Exploit();
        assertTrue(e.bridgeSmall(1000), "u64 value decodes on Solana");
        assertEq(e.solana().minted(), 1000, "solana minted 1000");
        assertEq(e.ds().burned(), 1000, "1000 burned on EVM");
        assertEq(e.ds().balanceOf(address(e)), AMOUNT - 1000, "user balance reduced by 1000");
    }

    /// The boundary is inclusive: exactly type(uint64).max passes the cap and is minted in full.
    function test_patched_u64MaxStillBridges() public {
        Exploit e = new Exploit();
        uint256 maxU64 = uint256(type(uint64).max);
        assertTrue(e.bridgeSmall(maxU64), "u64 max decodes on Solana");
        assertEq(e.solana().minted(), maxU64, "solana minted u64 max");
        assertEq(e.ds().balanceOf(SINK), maxU64, "u64 max burned on EVM");
        assertEq(e.ds().balanceOf(address(e)), 1, "user keeps the 1 token above u64 max");
    }
}
