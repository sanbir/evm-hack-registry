// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Payment stores every executed
// distribution digest in `used` and distribute() rejects a digest it has already seen, the
// fix NetMind shipped after the Quantstamp audit. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/59205-signature-replay-quantstamp-netmind-markdown.sol";

// Patch verification for finding 59205 (NetMind Payment.distribute signature replay).
// The control (the replay succeeds on the original code) is the PoC's own test,
// test/59205-signature-replay-quantstamp-netmind-markdown_exp.sol:test_exploit_second_use_moves_three.
//
// Run: forge test --offline -vv
contract SignatureReplayPatchTest is Test {
    address internal constant GPU = 0x1111111111111111111111111111111111111111;
    // Anvil/Hardhat default account 0: the authorized signer the PoC's signature was made with.
    uint256 internal constant SIGNER_PK = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;
    address internal constant SIGNER = 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266;
    address internal constant FEE_TO = 0x000000000000000000000000000000000000fEE2;
    uint256 internal constant EXPIR = 2_000_000_000;
    // The exact signature the Exploit replays.
    bytes internal constant SIG =
        hex"6c65eee89f4313e352fe854000eabbf4e7e13a06b87fba39947ee804026c2b7e06b9d7b8d9559a2b812d4124164fc6cf922836c49dab06ca395c9b34766a47731c";

    NMT internal token;
    Payment internal payment;

    function _deployAndDeposit() internal {
        token = new NMT();
        payment = new Payment(token, SIGNER, FEE_TO);
        token.mint(address(this), 10 ether);
        token.approve(address(payment), 10 ether);
        payment.deposit(1, 10 ether);
    }

    function _sign(uint256 paymentId, address gpu, uint256 gpuFee, uint256 platFee) internal view returns (bytes memory) {
        bytes32 digest = payment.hashDistribution(paymentId, gpu, gpuFee, platFee, EXPIR);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(SIGNER_PK, digest);
        return abi.encodePacked(r, s, v);
    }

    /// Same attack, patched Payment: the Exploit's second distribute() with the same signature
    /// reverts with "replay", so run() rolls back. Step by step, the first use pays exactly the
    /// signed 2 + 1 NMT, the replay is rejected and the other 7 NMT of Bob's deposit stay put.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        vm.expectRevert(bytes("replay"));
        exploit.run();
        assertEq(exploit.gpuPaid(), 0, "exploit recorded no GPU payout");
        assertEq(exploit.distributed(), 0, "exploit recorded no distribution");

        // The same sequence with the victim's state observable after the rejected replay.
        _deployAndDeposit();
        payment.distribute(1, GPU, 2 ether, 1 ether, EXPIR, SIG);
        vm.expectRevert(bytes("replay"));
        payment.distribute(1, GPU, 2 ether, 1 ether, EXPIR, SIG);

        (uint256 balance, uint256 distributed) = payment.payments(1);
        assertEq(balance, 10 ether, "deposit recorded");
        assertEq(distributed, 3 ether, "only the signed 3 NMT distributed");
        assertEq(token.balanceOf(GPU), 2 ether, "GPU provider paid once");
        assertEq(token.balanceOf(FEE_TO), 1 ether, "feeTo paid once");
        assertEq(token.balanceOf(address(payment)), 7 ether, "rest of Bob's deposit stays");
        assertTrue(payment.used(payment.hashDistribution(1, GPU, 2 ether, 1 ether, EXPIR)), "digest consumed");
    }

    /// Honest flow: distinct signed distributions on the same payment all execute, each pays
    /// exactly what was signed, and the funds check still caps the total at the deposit.
    function test_patched_distinctDistributionsStillPay() public {
        _deployAndDeposit();

        payment.distribute(1, GPU, 2 ether, 1 ether, EXPIR, SIG);
        payment.distribute(1, GPU, 3 ether, 1 ether, EXPIR, _sign(1, GPU, 3 ether, 1 ether));

        (, uint256 distributed) = payment.payments(1);
        assertEq(distributed, 7 ether, "2+1 then 3+1 NMT distributed");
        assertEq(token.balanceOf(GPU), 5 ether, "GPU provider paid 2 + 3");
        assertEq(token.balanceOf(FEE_TO), 2 ether, "feeTo paid 1 + 1");
        assertEq(token.balanceOf(address(payment)), 3 ether, "3 NMT left");

        // A fresh signature that would exceed the deposit is still refused by the funds check.
        bytes memory tooMuch = _sign(1, GPU, 3 ether, 1 ether + 1);
        vm.expectRevert(bytes("funds"));
        payment.distribute(1, GPU, 3 ether, 1 ether + 1, EXPIR, tooMuch);

        // A signature from anyone else is still rejected.
        bytes32 digest = payment.hashDistribution(1, GPU, 1 ether, 0, EXPIR);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(uint256(0xBEEF), digest);
        vm.expectRevert(bytes("sig"));
        payment.distribute(1, GPU, 1 ether, 0, EXPIR, abi.encodePacked(r, s, v));
    }
}
