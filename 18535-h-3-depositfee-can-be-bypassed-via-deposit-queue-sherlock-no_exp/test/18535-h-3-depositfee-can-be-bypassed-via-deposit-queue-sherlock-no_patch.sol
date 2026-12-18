// SPDX-License-Identifier: MIT
pragma solidity 0.8.17;

import {Test} from "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Carousel.mintDepositInQueue()
// charges the same time-based depositFee as a direct deposit, through the
// getEpochDepositFee() helper, as Y2K shipped in Earthquake PR #126 (commit f6e9e28).
// Everything else is byte-for-byte the vulnerable file.
import "../patch/src/test/18535-h-3-depositfee-can-be-bypassed-via-deposit-queue-sherlock-no.sol";
// The ORIGINAL file, imported under a namespace so both versions compile side by side
// (the control test below runs the attack against it).
import "./18535-h-3-depositfee-can-be-bypassed-via-deposit-queue-sherlock-no.sol" as Orig;

// Patch verification for finding 18535 (Sherlock 2023-03-Y2K #75, H-3: depositFee can be
// bypassed via the deposit queue). Scenario = the PoC's Foundry test: relayerFee 1e18,
// depositFee 250 bps (the constructor maximum), 100e18 deposits, warped to epochBegin
// so the linear fee is at its maximum.
//
// Run offline: forge test --offline -vv
contract DepositFeeQueuePatchTest is Test {
    uint256 internal constant EPOCH = 1;
    uint256 internal constant RELAYER_FEE = 1 ether;
    uint256 internal constant DEPOSIT_FEE_BPS = 250;
    uint256 internal constant AMOUNT = 100 ether;
    uint256 internal constant MAX_FEE = (AMOUNT * DEPOSIT_FEE_BPS) / 10000; // 2.5e18

    address internal constant TREASURY = address(0x7EA5);
    address internal directUser = address(0xD1); // honest late direct depositor
    address internal attacker = address(0xA77ACC); // queue deposit + self-relayed mint
    address internal relayer = address(0x4E1A); // independent relayer (functionality tests)

    uint40 internal epochBegin;

    function setUp() public {
        vm.warp(1_675_884_389);
        epochBegin = uint40(block.timestamp + 100);
    }

    // ------------------------------------------------------------------ helpers

    function _args(address asset, address emissions) internal view returns (Carousel.ConstructorArgs memory) {
        return Carousel.ConstructorArgs({
            isWETH: false,
            assetAddress: asset,
            name: "Carousel",
            symbol: "CAR",
            tokenURI: "uri",
            token: address(0x1234),
            strike: 1e18,
            controller: address(this),
            treasury: TREASURY,
            emissionsToken: emissions,
            relayerFee: RELAYER_FEE,
            depositFee: DEPOSIT_FEE_BPS
        });
    }

    /// Patched Carousel; this test contract is factory + controller, epoch 1 created now.
    function _deployPatched() internal returns (Carousel vault, MockERC20 asset) {
        asset = new MockERC20("Underlying", "UND");
        MockERC20 emissions = new MockERC20("Emissions", "EMI");
        vault = new Carousel(_args(address(asset), address(emissions)));
        vault.setEpoch(epochBegin, epochBegin + 100, EPOCH);
        _fund(address(asset), address(vault), directUser);
        _fund(address(asset), address(vault), attacker);
    }

    function _fund(address asset, address vault, address user) internal {
        MockERC20(asset).mint(user, AMOUNT);
        vm.prank(user);
        MockERC20(asset).approve(vault, type(uint256).max);
    }

    // ------------------------------------------------------------------ control

    /// Control: on the ORIGINAL Carousel the queue path pays no deposit fee.
    function test_vulnerable_queueMintSkipsDepositFee() public {
        Orig.MockERC20 asset = new Orig.MockERC20("Underlying", "UND");
        Orig.MockERC20 emissions = new Orig.MockERC20("Emissions", "EMI");
        Orig.Carousel vault = new Orig.Carousel(
            Orig.Carousel.ConstructorArgs({
                isWETH: false,
                assetAddress: address(asset),
                name: "Carousel",
                symbol: "CAR",
                tokenURI: "uri",
                token: address(0x1234),
                strike: 1e18,
                controller: address(this),
                treasury: TREASURY,
                emissionsToken: address(emissions),
                relayerFee: RELAYER_FEE,
                depositFee: DEPOSIT_FEE_BPS
            })
        );
        vault.setEpoch(epochBegin, epochBegin + 100, EPOCH);
        _fund(address(asset), address(vault), directUser);
        _fund(address(asset), address(vault), attacker);
        vm.warp(epochBegin);

        vm.prank(directUser);
        vault.deposit(EPOCH, AMOUNT, directUser);
        uint256 directFee = asset.balanceOf(TREASURY);
        uint256 directShares = vault.balanceOf(directUser, EPOCH);
        assertEq(directFee, MAX_FEE, "direct path pays the full 2.5% fee");

        vm.prank(attacker);
        vault.deposit(0, AMOUNT, attacker);
        vm.prank(attacker);
        vault.mintDepositInQueue(EPOCH, 1);

        uint256 queueFee = asset.balanceOf(TREASURY) - directFee;
        uint256 attackerShares = vault.balanceOf(attacker, EPOCH);
        assertEq(queueFee, 0, "HARM: queue path pays no deposit fee");
        assertEq(attackerShares, AMOUNT - RELAYER_FEE, "99e18 shares");
        assertEq(asset.balanceOf(attacker), RELAYER_FEE, "relayer fee recovered by self-relaying");
        assertGt(attackerShares, directShares, "HARM: fee-dodger out-mints the fee payer");

        emit log_named_uint("direct fee to treasury", directFee);
        emit log_named_uint("queue fee to treasury", queueFee);
        emit log_named_uint("attacker shares", attackerShares);
        emit log_named_uint("direct shares", directShares);
    }

    // ------------------------------------------------------------------ patched

    /// Same attack, patched Carousel: the self-relayed queue mint pays the same fee as
    /// a direct deposit, so the fee-dodge gains nothing and the treasury is paid.
    function test_patched_exploitBlocked() public {
        (Carousel vault, MockERC20 asset) = _deployPatched();
        vm.warp(epochBegin);

        vm.prank(directUser);
        vault.deposit(EPOCH, AMOUNT, directUser);
        uint256 directFee = asset.balanceOf(TREASURY);
        uint256 directShares = vault.balanceOf(directUser, EPOCH);
        assertEq(directFee, MAX_FEE, "direct path unchanged: 2.5e18 fee");
        assertEq(directShares, AMOUNT - MAX_FEE, "direct path unchanged: 97.5e18 shares");

        vm.prank(attacker);
        vault.deposit(0, AMOUNT, attacker);
        vm.prank(attacker);
        vault.mintDepositInQueue(EPOCH, 1);

        uint256 queueFee = asset.balanceOf(TREASURY) - directFee;
        uint256 attackerShares = vault.balanceOf(attacker, EPOCH);
        uint256 attackerAssets = asset.balanceOf(attacker); // relayer fee recovered
        assertEq(queueFee, MAX_FEE, "queue mint now pays the full 2.5e18 deposit fee");
        assertEq(attackerShares, AMOUNT - MAX_FEE - RELAYER_FEE, "96.5e18 shares");
        assertEq(attackerAssets, RELAYER_FEE, "self-relay still recovers only the relayer fee");
        // Net position equals the honest depositor's: no fee advantage left.
        assertEq(attackerShares + attackerAssets, directShares, "no advantage over a direct deposit");
        assertEq(asset.balanceOf(address(vault)), directShares + attackerShares, "vault holds exactly the minted shares");

        emit log_named_uint("direct fee to treasury", directFee);
        emit log_named_uint("queue fee to treasury", queueFee);
        emit log_named_uint("attacker shares", attackerShares);
        emit log_named_uint("direct shares", directShares);
    }

    /// Honest queue use: a deposit queued for the next epoch and minted by an independent
    /// relayer at epoch creation pays no deposit fee (the linear fee starts at 0), the
    /// user gets assets - relayerFee and the relayer is paid, exactly as before.
    function test_patched_relayerMintAtEpochCreationStillFeeFree() public {
        MockERC20 asset = new MockERC20("Underlying", "UND");
        MockERC20 emissions = new MockERC20("Emissions", "EMI");
        Carousel vault = new Carousel(_args(address(asset), address(emissions)));
        _fund(address(asset), address(vault), directUser);

        // Queue first (epoch 0 is always open), then the next epoch is created.
        vm.prank(directUser);
        vault.deposit(0, AMOUNT, directUser);
        vault.setEpoch(epochBegin, epochBegin + 100, EPOCH);

        (uint256 fee, uint256 after_) = vault.getEpochDepositFee(EPOCH, AMOUNT);
        assertEq(fee, 0, "fee is 0 at epoch creation");
        assertEq(after_, AMOUNT);

        vm.prank(relayer);
        vault.mintDepositInQueue(EPOCH, 1);

        assertEq(vault.balanceOf(directUser, EPOCH), AMOUNT - RELAYER_FEE, "user shares = assets - relayerFee");
        assertEq(asset.balanceOf(relayer), RELAYER_FEE, "relayer paid");
        assertEq(asset.balanceOf(TREASURY), 0, "no deposit fee at epoch creation");
        assertEq(vault.getDepositQueueLenght(), 0, "queue emptied");
    }

    /// Mid-window, several queued deposits: each pays the fee for the moment it is minted
    /// (half the window = 125 bps), the relayer gets one relayerFee per item, and the fee
    /// matches what a direct deposit pays at the same moment.
    function test_patched_queueMintChargesSameFeeAsDirectDeposit() public {
        (Carousel vault, MockERC20 asset) = _deployPatched();
        address user2 = address(0xD2);
        _fund(address(asset), address(vault), user2);

        vm.prank(attacker);
        vault.deposit(0, AMOUNT, attacker);
        vm.prank(user2);
        vault.deposit(0, AMOUNT, user2);

        vm.warp(epochBegin - 50); // half of the 100 s deposit window
        uint256 halfFee = (AMOUNT * 125) / 10000; // 1.25e18
        (uint256 fee,) = vault.getEpochDepositFee(EPOCH, AMOUNT);
        assertEq(fee, halfFee, "linear fee at half window");

        vm.prank(relayer);
        vault.mintDepositInQueue(EPOCH, 10); // clamps to the 2 queued items

        assertEq(vault.balanceOf(attacker, EPOCH), AMOUNT - halfFee - RELAYER_FEE, "queued user 1 shares");
        assertEq(vault.balanceOf(user2, EPOCH), AMOUNT - halfFee - RELAYER_FEE, "queued user 2 shares");
        assertEq(asset.balanceOf(TREASURY), 2 * halfFee, "treasury gets both fees");
        assertEq(asset.balanceOf(relayer), 2 * RELAYER_FEE, "relayer paid per item");

        // A direct deposit at the same moment pays the same fee.
        vm.prank(directUser);
        vault.deposit(EPOCH, AMOUNT, directUser);
        assertEq(asset.balanceOf(TREASURY), 3 * halfFee, "direct fee == queue fee");
        assertEq(vault.balanceOf(directUser, EPOCH), AMOUNT - halfFee, "direct shares");
    }

    /// Why this page has no Playground Patched mode: the Playground exploit (Exploit.run)
    /// creates the epoch and mints from the queue in the same block, at epoch creation,
    /// where the linear fee is 0 for direct and queue deposits alike. On the patched code
    /// the run therefore completes exactly as on the original one.
    function test_patched_playgroundRunIsAtZeroFeeInstant() public {
        Exploit exploit = new Exploit();
        exploit.run();
        (uint256 fee,) = exploit.vault().getEpochDepositFee(EPOCH, AMOUNT);
        assertEq(fee, 0, "Playground run happens at epoch creation: fee schedule is 0");
        assertEq(exploit.treasuryFeeFromQueue(), 0, "nothing owed, nothing charged");
        assertEq(exploit.attackerShares(), AMOUNT - RELAYER_FEE, "same result as the original code");
    }
}
