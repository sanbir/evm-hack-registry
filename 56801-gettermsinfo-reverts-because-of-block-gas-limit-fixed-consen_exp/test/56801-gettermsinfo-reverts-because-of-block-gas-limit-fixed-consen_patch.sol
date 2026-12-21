// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): getTermsInfo takes
// _tokenIndex and reads one 116-byte record, the fix MetaMask shipped in
// delegation-framework commit 49b57f4. The Exploit sends the same calldata as
// before (it reaches the old selectors through IMultiTokenPeriodEnforcerV1,
// because the patched contract no longer has them).
import "../patch/src/test/56801-gettermsinfo-reverts-because-of-block-gas-limit-fixed-consen.sol";

// Patch verification for finding 56801 (getTermsInfo scans every terms record).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/56801-gettermsinfo-reverts-because-of-block-gas-limit-fixed-consen_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56801PatchTest is Test {
    address internal constant RECEIVER = 0x3333333333333333333333333333333333333333;

    /// Same attack, patched enforcer: the first old-selector getTermsInfo call hits
    /// no function and reverts, so run() never reaches the gas-capped late redeem.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes(""));
        e.run();

        // Same old redeem calldata against a funded patched enforcer: the scan
        // selector is gone, so 1000 DGT stays put.
        Mini token = new Mini();
        MultiTokenPeriodEnforcer enforcer = new MultiTokenPeriodEnforcer(token);
        token.mint(address(enforcer), 1_000 ether);

        uint256 n = 200;
        bytes memory terms = new bytes(n * 116);
        for (uint256 i; i < n; ++i) {
            address who = i + 1 == n ? address(token) : address(uint160(0xA000 + i));
            uint256 amount = i + 1 == n ? uint256(1_000 ether) : uint256(1 ether);
            uint256 off = i * 116;
            assembly {
                let p := add(add(terms, 32), off)
                mstore(p, shl(96, who))
                mstore(add(p, 20), amount)
                mstore(add(p, 52), 86400)
                mstore(add(p, 84), 1)
            }
        }

        (bool ok,) = address(enforcer).call(
            abi.encodeWithSignature("redeem(bytes,address,address)", terms, address(token), RECEIVER)
        );
        assertFalse(ok, "old redeem selector is gone");
        assertEq(token.balanceOf(address(enforcer)), 1_000 ether, "1000 DGT still in the enforcer");
        assertEq(token.balanceOf(RECEIVER), 0, "receiver got nothing from the old selector");
    }

    /// An honest caller redeems the last of 200 records by index: 1000 DGT moves
    /// and the lookup stays far under a full scan.
    function test_patched_indexedRedeemStillWorks() public {
        Mini token = new Mini();
        MultiTokenPeriodEnforcer enforcer = new MultiTokenPeriodEnforcer(token);
        token.mint(address(enforcer), 1_000 ether);

        uint256 n = 200;
        bytes memory terms = new bytes(n * 116);
        for (uint256 i; i < n; ++i) {
            address who = i + 1 == n ? address(token) : address(uint160(0xA000 + i));
            uint256 amount = i + 1 == n ? uint256(1_000 ether) : uint256(1 ether);
            uint256 off = i * 116;
            assembly {
                let p := add(add(terms, 32), off)
                mstore(p, shl(96, who))
                mstore(add(p, 20), amount)
                mstore(add(p, 52), 86400)
                mstore(add(p, 84), 1)
            }
        }

        (address token_, uint256 periodAmount_, uint256 periodDuration_, uint256 startDate_) =
            enforcer.getTermsInfo(terms, n - 1);
        assertEq(token_, address(token), "index 199 is the delegated token");
        assertEq(periodAmount_, 1_000 ether, "periodAmount at index 199");
        assertEq(periodDuration_, 86400, "periodDuration at index 199");
        assertEq(startDate_, 1, "startDate at index 199");

        uint256 g0 = gasleft();
        enforcer.redeem(terms, address(token), RECEIVER, n - 1);
        uint256 used = g0 - gasleft();

        assertEq(token.balanceOf(RECEIVER), 1_000 ether, "indexed redeem moved 1000");
        assertEq(token.balanceOf(address(enforcer)), 0, "nothing left locked");
        assertLt(used, 200_000, "indexed path is far under a full scan");
        emit log_named_uint("indexedRedeemGas", used);

        vm.expectRevert(bytes("MultiTokenPeriodEnforcer:invalid-token-index"));
        enforcer.getTermsInfo(terms, n);

        vm.expectRevert(bytes("MultiTokenPeriodEnforcer:token-mismatch"));
        enforcer.redeem(terms, address(token), RECEIVER, 0);
    }
}
