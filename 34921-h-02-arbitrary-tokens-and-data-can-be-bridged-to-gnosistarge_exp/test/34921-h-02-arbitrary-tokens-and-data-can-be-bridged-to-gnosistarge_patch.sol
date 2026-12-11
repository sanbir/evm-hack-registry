// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GnosisTargetDispenserL2 no longer
// has the `onTokenBridged` callback, the fix Olas shipped in autonolas-tokenomics PR #156.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/34921-h-02-arbitrary-tokens-and-data-can-be-bridged-to-gnosistarge.sol";

/// @dev Minimal stand-in for the Gnosis AMB Home proxy (`l2MessageRelayer`): while delivering a
///      message it exposes the L1 sender through `messageSender()`, as the real AMB does.
contract AmbHomeStub {
    address public messageSender;

    function deliver(address target, address l1Sender, bytes calldata data) external {
        messageSender = l1Sender;
        GnosisTargetDispenserL2(payable(target)).receiveMessage(data);
        messageSender = address(0);
    }
}

/// @dev An honest staking proxy: `deposit` pulls the OLAS the dispenser approved.
contract HonestStakingTarget {
    ERC20 public immutable olas;

    constructor(ERC20 _olas) {
        olas = _olas;
    }

    function deposit(uint256 amount) external {
        olas.transferFrom(msg.sender, address(this), amount);
    }
}

// Patch verification for finding 34921 (Olas H-02: arbitrary tokens and data bridged to
// GnosisTargetDispenserL2). The control (the attack succeeds on the original code) is the PoC's
// own test, test/34921-h-02-arbitrary-tokens-and-data-can-be-bridged-to-gnosistarge_exp.sol.
//
// Run offline: forge test --offline -vv
contract GnosisTargetDispenserL2PatchTest is Test {
    address internal constant L1_DEPOSIT_PROCESSOR = address(0x1111); // the only legitimate L1 sender
    uint256 internal constant WITHHELD = 100 ether;

    /// Same attack, patched dispenser: the mediator's `onTokenBridged` callback hits no function,
    /// so the forged staking data is never processed and the dispenser keeps its 100 OLAS.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        ERC20 olas = exploit.olas();
        GnosisTargetDispenserL2 dispenser = exploit.dispenser();
        assertEq(olas.balanceOf(address(dispenser)), WITHHELD, "setup: dispenser holds incentives");

        vm.expectRevert(bytes(""));
        exploit.run();

        // Nothing moved: the incentives stay in the dispenser, no forged batch was processed.
        assertEq(olas.balanceOf(address(dispenser)), WITHHELD, "dispenser keeps its OLAS");
        assertEq(olas.balanceOf(address(exploit)), 0, "attacker target got nothing");
        assertEq(exploit.stolen(), 0, "nothing stolen");
        assertEq(dispenser.stakingBatchNonce(), 0, "no batch processed");
        assertEq(dispenser.withheldAmount(), 0, "no amounts withheld or queued");
        assertEq(exploit.junk().balanceOf(address(dispenser)), 0, "junk bridge rolled back");
    }

    /// The legitimate path still works: OLAS arrives as a plain token transfer and the staking data
    /// from the L1 deposit processor arrives through the AMB, which `_receiveMessage` authenticates.
    function test_patched_ambStakingDataFromL1ProcessorStillDistributes() public {
        (GnosisTargetDispenserL2 dispenser, ERC20 olas, AmbHomeStub amb) = _deploy();
        HonestStakingTarget target = new HonestStakingTarget(olas);

        // Tokens bridged with relayTokens(): credited to the dispenser, no callback, no data.
        olas.mint(address(dispenser), WITHHELD);

        amb.deliver(address(dispenser), L1_DEPOSIT_PROCESSOR, _stakingData(address(target), 60 ether));

        assertEq(olas.balanceOf(address(target)), 60 ether, "target received its incentives");
        assertEq(olas.balanceOf(address(dispenser)), 40 ether, "rest stays in the dispenser");
        assertEq(dispenser.stakingBatchNonce(), 1, "batch processed");
    }

    /// The only remaining data path rejects anyone but the L1 deposit processor.
    function test_patched_ambDataFromOtherL1SenderReverts() public {
        (GnosisTargetDispenserL2 dispenser, ERC20 olas, AmbHomeStub amb) = _deploy();
        olas.mint(address(dispenser), WITHHELD);
        address attackerL1 = address(0xBAD);

        vm.expectRevert(
            abi.encodeWithSelector(IBridgeErrors.WrongMessageSender.selector, attackerL1, L1_DEPOSIT_PROCESSOR)
        );
        amb.deliver(address(dispenser), attackerL1, _stakingData(attackerL1, WITHHELD));

        assertEq(olas.balanceOf(address(dispenser)), WITHHELD, "dispenser keeps its OLAS");
        assertEq(dispenser.stakingBatchNonce(), 0, "no batch processed");
    }

    function _deploy() internal returns (GnosisTargetDispenserL2 dispenser, ERC20 olas, AmbHomeStub amb) {
        olas = new ERC20("Autonolas", "OLAS");
        StakingFactoryStub factory = new StakingFactoryStub();
        factory.setEmissions(type(uint256).max);
        amb = new AmbHomeStub();
        dispenser = new GnosisTargetDispenserL2(
            address(olas), address(factory), address(amb), L1_DEPOSIT_PROCESSOR, 1, address(new HomeOmniBridgeStub())
        );
    }

    function _stakingData(address target, uint256 amount) internal pure returns (bytes memory) {
        address[] memory targets = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        targets[0] = target;
        amounts[0] = amount;
        return abi.encode(targets, amounts);
    }
}
