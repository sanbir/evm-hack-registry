// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CDS._verify hashes
// (msg.sender, index, excessProfitCumulativeValue, nonce), so an admin signature is
// valid only for the owner and deposit index it was issued for. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/45458-h-5-cds-owners-can-withdraw-more-than-expected-via-manipulat.sol";

// Patch verification for finding 45458 (CDS.withdraw accepts a replayed excessProfitCumulativeValue).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45458-h-5-cds-owners-can-withdraw-more-than-expected-via-manipulat_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45458PatchTest is Test {
    // Anvil account #0, the CDS ADMIN (0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266).
    uint256 constant ADMIN_KEY = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;

    function _sign(address owner, uint64 index, uint256 excess, uint256 nonce) internal pure returns (bytes memory) {
        bytes32 hash = keccak256(abi.encode(owner, index, excess, nonce));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ADMIN_KEY, hash);
        return abi.encodePacked(r, s, v);
    }

    function _setup() internal returns (Token usda, CDS cds) {
        usda = new Token("USDA");
        cds = new CDS(usda);
        cds.open(1, address(this), 1000 ether);
        usda.mint(address(cds), 3000 ether);
    }

    /// Same attack, patched CDS: the stale (excess = 0, nonce = 1) signature does not
    /// cover this owner and deposit index, so withdraw reverts with NotAdmin and the
    /// CDS keeps all 3,000 USDA.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Token usda = exploit.usda();
        CDS cds = exploit.cds();
        assertEq(cds.ADMIN(), vm.addr(ADMIN_KEY), "setup: admin key");

        vm.expectRevert(CDS.NotAdmin.selector);
        exploit.run();

        assertEq(usda.balanceOf(address(this)), 0, "owner received nothing");
        assertEq(usda.balanceOf(address(exploit)), 0, "exploit received nothing");
        assertEq(cds.paid(), 0, "cds paid nothing");
        assertEq(usda.balanceOf(address(cds)), 0, "run() reverted as a whole, mint rolled back too");
    }

    /// The replay the finding describes, against the patched CDS: a genuine admin signature
    /// with excess 0 that was issued for ANOTHER owner, or for another of this owner's deposits,
    /// cannot be used to withdraw deposit 1. The 3,000 USDA stay in the CDS.
    function test_patched_signatureForOtherDepositRejected() public {
        (Token usda, CDS cds) = _setup();

        bytes memory otherOwnersSig = _sign(address(0xB0B), 1, 0, 1);
        vm.expectRevert(CDS.NotAdmin.selector);
        cds.withdraw(1, 0, 1, otherOwnersSig);

        bytes memory otherIndexSig = _sign(address(this), 2, 0, 1);
        vm.expectRevert(CDS.NotAdmin.selector);
        cds.withdraw(1, 0, 1, otherIndexSig);

        assertEq(usda.balanceOf(address(cds)), 3000 ether, "cds keeps 3000");
        assertEq(usda.balanceOf(address(this)), 0, "owner received nothing");
    }

    /// Honest flow: the backend signs the current excess (1e11) for this owner's deposit 1,
    /// and withdraw pays principal + profit = 2,000 USDA, leaving 1,000 for the other owners.
    function test_patched_honestWithdrawPaysCurrentExcess() public {
        (Token usda, CDS cds) = _setup();

        cds.withdraw(1, 1e11, 2, _sign(address(this), 1, 1e11, 2));

        assertEq(usda.balanceOf(address(this)), 2000 ether, "owner paid 2000");
        assertEq(cds.paid(), 2000 ether, "cds paid 2000");
        assertEq(cds.honestPayout(1000 ether), 2000 ether, "matches the honest quote");
        assertEq(usda.balanceOf(address(cds)), 1000 ether, "other owners keep 1000");
    }
}
