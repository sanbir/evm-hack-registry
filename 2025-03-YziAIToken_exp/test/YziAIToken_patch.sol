// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import "forge-std/Test.sol";

// Patch verification for the Yzi AI (YziLabs) backdoor, BSC, March 2025.
//
// The fix (patch/fix.diff): the `msg.sender == manager && amount == 1199002345` branch at
// the top of transferFrom() is deleted. That branch minted supply * 10000 YziAI to the token
// and sold balanceOf(to) * 1000 of it into the YziAI/WBNB pair, sending the BNB to manager.
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings, immutables carried over;
// it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2025-03-YziAIToken_exp --match-path test/YziAIToken_patch.sol -vv

interface IYzi {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
    function approve(address spender, uint256 amount) external returns (bool);
    function allowance(address owner, address spender) external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function totalSupply() external view returns (uint256);
}

contract YziAITokenPatchTest is Test {
    address constant ATTACKER = 0x63FC3fF98De8d5cA900e68E6c6F41a7CA949c453; // == the token's `manager`
    address constant WBNB = 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c;
    address constant CAKE_LP = 0xb53C43dEbCdB1055620d17D0d3aE3cc63eCe0919;
    IYzi constant YZI = IYzi(0x7fDfF64Bf87bad52e6430BDa30239bD182389Ee3);
    uint256 constant MAGIC = 1_199_002_345;
    string constant PATCHED_RUNTIME = "patch/runtime/0x7fdff64bf87bad52e6430bda30239bd182389ee3.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 47_838_545 - 1);
        vm.label(ATTACKER, "Attacker/manager");
        vm.label(WBNB, "WBNB");
        vm.label(address(YZI), "YziAI");
        vm.label(CAKE_LP, "YziAI/WBNB pair");
    }

    function _applyPatch() internal {
        vm.etch(address(YZI), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The attack of test/YziAIToken_exp.sol, sent as the real transaction was: from the
    /// manager EOA (msg.sender == tx.origin == manager).
    function _attack() internal {
        vm.prank(ATTACKER, ATTACKER);
        YZI.transferFrom(CAKE_LP, CAKE_LP, MAGIC);
    }

    /// Control: the original code lets the manager drain the pair's WBNB.
    function test_vulnerable_managerDrainsPool() public {
        uint256 bnbBefore = ATTACKER.balance;
        uint256 poolWbnbBefore = IERC20Like(WBNB).balanceOf(CAKE_LP);
        uint256 supplyBefore = YZI.totalSupply();
        _attack();
        uint256 profit = ATTACKER.balance - bnbBefore;
        emit log_named_decimal_uint("vulnerable: attacker BNB profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: pool WBNB before", poolWbnbBefore, 18);
        emit log_named_decimal_uint("vulnerable: pool WBNB after", IERC20Like(WBNB).balanceOf(CAKE_LP), 18);
        emit log_named_decimal_uint("vulnerable: YziAI minted", YZI.totalSupply() - supplyBefore, 18);
        assertGt(profit, 376 ether, "vulnerable token should let manager drain the pool");
        assertLt(IERC20Like(WBNB).balanceOf(CAKE_LP), 1 ether, "pool WBNB drained");
    }

    /// The patched token: the same call is an ordinary transferFrom, which needs the pair's
    /// allowance; it reverts and the pool keeps everything.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 bnbBefore = ATTACKER.balance;
        uint256 poolWbnbBefore = IERC20Like(WBNB).balanceOf(CAKE_LP);
        uint256 poolYziBefore = YZI.balanceOf(CAKE_LP);
        uint256 supplyBefore = YZI.totalSupply();
        assertEq(YZI.allowance(CAKE_LP, ATTACKER), 0, "pair never approved the manager");

        vm.expectRevert(
            abi.encodeWithSignature("ERC20InsufficientAllowance(address,uint256,uint256)", ATTACKER, 0, MAGIC)
        );
        _attack();

        emit log_named_decimal_uint("patched: attacker BNB profit", ATTACKER.balance - bnbBefore, 18);
        emit log_named_decimal_uint("patched: pool WBNB after", IERC20Like(WBNB).balanceOf(CAKE_LP), 18);
        emit log_named_decimal_uint("patched: YziAI total supply", YZI.totalSupply(), 18);
        assertEq(ATTACKER.balance, bnbBefore, "attacker gains no BNB");
        assertEq(IERC20Like(WBNB).balanceOf(CAKE_LP), poolWbnbBefore, "pool keeps its WBNB");
        assertEq(YZI.balanceOf(CAKE_LP), poolYziBefore, "pool keeps its YziAI");
        assertEq(YZI.totalSupply(), supplyBefore, "nothing minted");
    }

    /// The patched token still works: an approved transferFrom moves exactly `amount` and
    /// spends the allowance.
    function test_patched_approvedTransferFromWorks() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        address carol = makeAddr("carol");
        deal(address(YZI), alice, 1_000 ether);

        vm.prank(alice);
        YZI.approve(bob, 400 ether);
        vm.prank(bob, bob);
        assertTrue(YZI.transferFrom(alice, carol, 250 ether));
        assertEq(YZI.balanceOf(alice), 750 ether, "alice debited");
        assertEq(YZI.balanceOf(carol), 250 ether, "carol credited");
        assertEq(YZI.allowance(alice, bob), 150 ether, "allowance spent");

        vm.prank(bob, bob);
        vm.expectRevert(
            abi.encodeWithSignature("ERC20InsufficientAllowance(address,uint256,uint256)", bob, 150 ether, 200 ether)
        );
        YZI.transferFrom(alice, carol, 200 ether);
    }

    /// The magic amount is now just an amount: with an allowance, the manager's
    /// transferFrom(…, 1199002345) moves exactly that much and mints and sells nothing.
    function test_patched_magicAmountIsOrdinaryTransfer() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address carol = makeAddr("carol");
        deal(address(YZI), alice, 1 ether);
        vm.prank(alice);
        YZI.approve(ATTACKER, MAGIC);

        uint256 supplyBefore = YZI.totalSupply();
        uint256 poolWbnbBefore = IERC20Like(WBNB).balanceOf(CAKE_LP);
        uint256 bnbBefore = ATTACKER.balance;
        vm.prank(ATTACKER, ATTACKER);
        assertTrue(YZI.transferFrom(alice, carol, MAGIC));
        assertEq(YZI.balanceOf(carol), MAGIC, "exactly the amount moved");
        assertEq(YZI.balanceOf(alice), 1 ether - MAGIC, "alice debited");
        assertEq(YZI.totalSupply(), supplyBefore, "no mint");
        assertEq(IERC20Like(WBNB).balanceOf(CAKE_LP), poolWbnbBefore, "no swap");
        assertEq(ATTACKER.balance, bnbBefore, "manager receives no BNB");
    }
}

interface IERC20Like {
    function balanceOf(address account) external view returns (uint256);
}
