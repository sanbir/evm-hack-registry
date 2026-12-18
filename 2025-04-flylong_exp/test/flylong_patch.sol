// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

// The PoC's own attack contract (FlyLongDrainAttack), interfaces and constants, reused unchanged.
import "./flylong_exp.sol";

// Patch verification for FlyLong (BSC, April 2025).
//
// The fix (patch/fix.diff): FlyLong.tokenMarketing() starts with `shouldTo()`, the contract's own
// `require(exemptTeam[msg.sender])` admin check, so only an existing exemptTeam member can grant the
// exemptTeam flag. The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/FlyLong.sol) compiled with the on-chain contract's exact compiler settings; it is built
// by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in
// "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2025-04-flylong_exp --match-path test/flylong_patch.sol -vv

interface IFlyLongAdmin {
    function teamTrading() external view returns (address);
    function exemptTeam(address account) external view returns (bool);
    function tokenSwap() external view returns (bool);
    function balanceOf(address account) external view returns (uint256);
    function tokenMarketing(address sellFromLiquidity) external;
    function tradingTake(address isMarketing, uint256 swapAuto) external;
    function transfer(address to, uint256 amount) external returns (bool);
}

contract FlyLongPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x9ca66a67dc3d77beb59dc11caf96677843797c08.hex";

    // The fork state already holds a 1-byte stub at this test contract's first CREATE address
    // (the original PoC's testExploit() hits CreateCollision there), so the attack is deployed
    // with CREATE2 instead.
    bytes32 constant SALT = keccak256("flylong_patch");

    // The sparse fork dump only holds the FlyLong slots the attack touched. The functionality test
    // needs the deployer: `teamTrading` (slot 14) is set once in the constructor and has no setter,
    // and the constructor's `exemptTeam[teamTrading] = true` (mapping at slot 20) is never cleared
    // by any function. Values read from BSC with `cast storage`/`cast call`.
    address constant TEAM_TRADING = 0x09Dd0143103203110B69E2B07ef4F7bC8BE6be5B;
    uint256 constant TEAM_TRADING_SLOT = 14;
    uint256 constant EXEMPT_TEAM_SLOT = 20;

    IFlyLongAdmin constant flg = IFlyLongAdmin(FLYLONG_TOKEN);
    IWBNBLike constant wbnb = IWBNBLike(WBNB_TOKEN);

    receive() external payable {}

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 48_768_031);
        vm.label(FLYLONG_TOKEN, "FlyLong");
        vm.label(FLYLONG_WBNB_PAIR, "FlyLong/WBNB Pair");
        vm.label(WBNB_TOKEN, "WBNB");
    }

    function _applyPatch() internal {
        vm.etch(FLYLONG_TOKEN, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original token the attack forges the pair's FLG balance and drains its WBNB.
    function test_vulnerable_pairDrained() public {
        uint256 pairWbnbBefore = wbnb.balanceOf(FLYLONG_WBNB_PAIR);
        vm.deal(address(this), 0); // the profit receiver starts with 0 BNB, as in the PoC
        FlyLongDrainAttack attack = new FlyLongDrainAttack{salt: SALT}(payable(address(this)));
        attack.run();
        emit log_named_decimal_uint("vulnerable: attacker BNB profit", address(this).balance, 18);
        emit log_named_decimal_uint("vulnerable: pair WBNB before", pairWbnbBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair WBNB after", wbnb.balanceOf(FLYLONG_WBNB_PAIR), 18);
        assertTrue(flg.exemptTeam(address(attack)), "attack contract made itself exemptTeam");
        assertGt(address(this).balance, 1.72 ether, "attacker profits");
        assertLt(wbnb.balanceOf(FLYLONG_WBNB_PAIR), 0.001 ether, "pair drained");
    }

    /// The patched token: the same attack reverts at tokenMarketing() and nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairWbnbBefore = wbnb.balanceOf(FLYLONG_WBNB_PAIR);
        uint256 pairFlgBefore = flg.balanceOf(FLYLONG_WBNB_PAIR);
        assertFalse(flg.tokenSwap(), "grant latch still open at the fork block");

        vm.deal(address(this), 0); // the profit receiver starts with 0 BNB, as in the PoC
        FlyLongDrainAttack attack = new FlyLongDrainAttack{salt: SALT}(payable(address(this)));
        vm.expectRevert(bytes(""));
        attack.run();

        emit log_named_decimal_uint("patched: attacker BNB", address(this).balance, 18);
        emit log_named_decimal_uint("patched: pair WBNB after", wbnb.balanceOf(FLYLONG_WBNB_PAIR), 18);
        assertEq(address(this).balance, 0, "attacker gains nothing");
        assertEq(wbnb.balanceOf(FLYLONG_WBNB_PAIR), pairWbnbBefore, "pair keeps its WBNB");
        assertEq(flg.balanceOf(FLYLONG_WBNB_PAIR), pairFlgBefore, "pair FLG balance not forged");
        assertFalse(flg.exemptTeam(address(attack)), "attack contract is not exemptTeam");
        assertFalse(flg.tokenSwap(), "grant latch untouched");

        // A direct call from any non-member reverts too, whatever the target's BNB balance.
        address stranger = makeAddr("stranger");
        vm.prank(stranger);
        vm.expectRevert(bytes(""));
        flg.tokenMarketing(stranger);
    }

    /// The patched token still serves its deployer: an exemptTeam member can grant the flag once,
    /// the new member can use the admin functions, and the deployer can still transfer FLG.
    function test_patched_teamCanStillGrantAndTransfer() public {
        _applyPatch();
        _loadDeployer();
        address team = flg.teamTrading();
        assertEq(team, TEAM_TRADING);
        assertTrue(flg.exemptTeam(team), "deployer is exemptTeam");

        address newMember = makeAddr("newMember"); // holds no BNB, like the deployer's intended target
        vm.prank(team);
        flg.tokenMarketing(newMember);
        assertTrue(flg.exemptTeam(newMember), "member grant still works");
        assertTrue(flg.tokenSwap(), "one-shot latch set as before");

        vm.prank(newMember);
        flg.tradingTake(newMember, 123 ether);
        assertEq(flg.balanceOf(newMember), 123 ether, "new member can use the admin path");

        // The deployer's transfer path is unchanged.
        address alice = makeAddr("alice");
        vm.prank(team);
        flg.tradingTake(team, 1000 ether);
        vm.prank(team);
        assertTrue(flg.transfer(alice, 400 ether));
        assertEq(flg.balanceOf(alice), 400 ether, "alice received FLG");
        assertEq(flg.balanceOf(team), 600 ether, "deployer debited");

        // Once the one-shot grant is used, even a member's further grants are no-ops (as before).
        address other = makeAddr("other");
        vm.prank(team);
        flg.tokenMarketing(other);
        assertFalse(flg.exemptTeam(other), "latch still closes the grant");
    }

    function _loadDeployer() internal {
        vm.store(FLYLONG_TOKEN, bytes32(TEAM_TRADING_SLOT), bytes32(uint256(uint160(TEAM_TRADING))));
        vm.store(FLYLONG_TOKEN, keccak256(abi.encode(TEAM_TRADING, EXEMPT_TEAM_SLOT)), bytes32(uint256(1)));
    }
}
