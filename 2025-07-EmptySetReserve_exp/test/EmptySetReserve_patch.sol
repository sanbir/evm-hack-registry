// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {EmptySetReserveAttack} from "./EmptySetReserve_exp.sol";

// Patch verification for the Empty Set Reserve stale-order drain (July 2025).
//
// The fix (patch/fix.diff): _updateOrder() records when an order is registered, and
// swap() refuses to fill an order more than ORDER_DURATION (30 days) after that, with
// "ReserveSwapper: order expired". The patched runtime in patch/runtime/<address>.hex is
// the patched source (patch/src/ReserveImpl.sol) compiled with the on-chain contract's
// exact compiler settings (solc 0.5.17, optimizer 200 runs); it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode. It is etched over the implementation the Reserve proxy
// delegatecalls into.
//
// Run offline: _shared/run_poc.sh 2025-07-EmptySetReserve_exp --match-path test/EmptySetReserve_patch.sol -vv

interface IReserve {
    function order(address makerToken, address takerToken) external view returns (uint256 price, uint256 amount);
    function registerOrder(address makerToken, address takerToken, uint256 price, uint256 amount) external;
    function swap(address makerToken, address takerToken, uint256 takerAmount) external;
}

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

contract EmptySetReservePatchTest is Test {
    address constant ATTACKER = 0xdDEB9e72fbecCa668fFD47314565954347ade522;
    address constant RESERVE_IMPL = 0x363aF3acFfEd0B7181C2E3c56C00922E142100a8;
    IReserve constant RESERVE = IReserve(0xD05aCe63789cCb35B9cE71d01e4d632a0486Da4B);
    IToken constant ESS = IToken(0x24aE124c4CC33D6791F8E8B63520ed7107ac8b3e);
    IToken constant COMP = IToken(0xc00e94Cb662C3520282E6f5717214004A7f26888);

    string constant PATCHED_RUNTIME = "patch/runtime/0x363af3acffed0b7181c2e3c56c00922e142100a8.hex";

    uint256 constant FORK_BLOCK = 22_988_103;
    uint256 constant ORDER_PRICE = 267_010_781_166_742_363_801_758; // ESS per COMP, 1e18-scaled
    uint256 constant ORDER_AMOUNT = 41_581_642_538_295_042_665; // COMP left in the order
    // The COMP/ESS order was registered by Empty Set governance (proposal 8) in block
    // 20,735,090, tx 0x437f110f..., at 2024-09-12T14:20:47Z.
    uint256 constant ORDER_REGISTERED_AT = 1_726_150_847;

    // Implementation's owner is kept at keccak256("emptyset.v2.implementation.owner").
    // The PoC's sparse state dump never read it; its value at the fork block is the
    // Empty Set timelock (last OwnerUpdate event, July 2021; also Registry.timelock()).
    bytes32 constant OWNER_SLOT = keccak256("emptyset.v2.implementation.owner");
    address constant TIMELOCK = 0x1bba92F379375387bf8F927058da14D47464cB7A;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(address(RESERVE), "Empty Set Reserve proxy");
        vm.label(RESERVE_IMPL, "Empty Set Reserve implementation");
        vm.label(address(ESS), "ESS");
        vm.label(address(COMP), "COMP");
    }

    function _applyPatch() internal {
        vm.etch(RESERVE_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// CREATE2: the PoC's state dump already has code at this test contract's first CREATE
    /// address (the original testExploit() hits CreateCollision there).
    function _newAttack() internal returns (EmptySetReserveAttack) {
        return new EmptySetReserveAttack{salt: bytes32(uint256(0xE5))}();
    }

    function _setOwner() internal {
        vm.store(address(RESERVE), OWNER_SLOT, bytes32(uint256(uint160(TIMELOCK))));
    }

    /// Control: on the original code the attack buys the order's COMP and nets ~0.416 ETH.
    function test_vulnerable_staleOrderDrainsComp() public {
        uint256 compBefore = COMP.balanceOf(address(RESERVE));
        uint256 ethBefore = ATTACKER.balance;

        _newAttack().execute();

        (, uint256 amountAfter) = RESERVE.order(address(COMP), address(ESS));
        emit log_named_decimal_uint("vulnerable: attacker ETH profit", ATTACKER.balance - ethBefore, 18);
        emit log_named_decimal_uint("vulnerable: Reserve COMP lost", compBefore - COMP.balanceOf(address(RESERVE)), 18);
        assertGt(ATTACKER.balance - ethBefore, 0.4 ether, "attacker profits");
        assertEq(compBefore - COMP.balanceOf(address(RESERVE)), ORDER_AMOUNT - 1, "order's COMP sold");
        assertEq(amountAfter, 1, "order emptied (1 wei rounding dust left)");
    }

    /// The same attack on the patched code: swap() reverts, the Reserve keeps its COMP.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 compBefore = COMP.balanceOf(address(RESERVE));
        uint256 essBefore = ESS.balanceOf(address(RESERVE));
        uint256 ethBefore = ATTACKER.balance;

        EmptySetReserveAttack attack = _newAttack();
        vm.expectRevert(bytes("ReserveSwapper: order expired"));
        attack.execute();

        (uint256 price, uint256 amount) = RESERVE.order(address(COMP), address(ESS));
        emit log_named_decimal_uint("patched: Reserve COMP", COMP.balanceOf(address(RESERVE)), 18);
        emit log_named_decimal_uint("patched: order amount left", amount, 18);
        assertEq(COMP.balanceOf(address(RESERVE)), compBefore, "Reserve keeps its COMP");
        assertEq(ESS.balanceOf(address(RESERVE)), essBefore, "no ESS taken");
        assertEq(ATTACKER.balance, ethBefore, "attacker gains nothing");
        assertEq(price, ORDER_PRICE, "order untouched");
        assertEq(amount, ORDER_AMOUNT, "order untouched");
    }

    /// With the fix in place since the order's real registration (12 Sep 2024), the order
    /// was fillable for 30 days and had long expired by the attack block.
    function test_patched_orderRegisteredSep2024ExpiredByAttack() public {
        _applyPatch();
        _setOwner();
        uint256 attackTime = block.timestamp;
        assertGt(attackTime, ORDER_REGISTERED_AT + 300 days, "attack ~10 months after registration");

        vm.warp(ORDER_REGISTERED_AT);
        vm.prank(TIMELOCK);
        RESERVE.registerOrder(address(COMP), address(ESS), ORDER_PRICE, ORDER_AMOUNT);

        // Day 29: an honest taker can still fill part of the order at its price.
        vm.warp(ORDER_REGISTERED_AT + 29 days);
        address taker = makeAddr("taker");
        uint256 essIn = ORDER_PRICE; // 1 COMP worth of ESS at the order price
        deal(address(ESS), taker, essIn);
        vm.startPrank(taker);
        ESS.approve(address(RESERVE), essIn);
        RESERVE.swap(address(COMP), address(ESS), essIn);
        vm.stopPrank();
        assertEq(COMP.balanceOf(taker), 1e18, "1 COMP while the order is live");

        // Attack block, ~10 months later: the same attack reverts.
        vm.warp(attackTime);
        EmptySetReserveAttack attack = _newAttack();
        vm.expectRevert(bytes("ReserveSwapper: order expired"));
        attack.execute();
        (, uint256 amount) = RESERVE.order(address(COMP), address(ESS));
        assertEq(amount, ORDER_AMOUNT - 1e18, "only the honest fill came out of the order");
    }

    /// The order book still works: a freshly registered order fills at its price and
    /// decrements its amount; after 30 days it expires; re-registering reopens it.
    function test_patched_freshOrderFillsThenExpires() public {
        _applyPatch();
        _setOwner();
        uint256 price = 500_000e18; // 500,000 ESS per COMP
        uint256 amount = 10e18;
        vm.prank(TIMELOCK);
        RESERVE.registerOrder(address(COMP), address(ESS), price, amount);

        address taker = makeAddr("taker");
        deal(address(ESS), taker, 4_000_000e18);
        vm.prank(taker);
        ESS.approve(address(RESERVE), type(uint256).max);

        uint256 reserveEss = ESS.balanceOf(address(RESERVE));
        vm.prank(taker);
        RESERVE.swap(address(COMP), address(ESS), 1_000_000e18);
        (, uint256 left) = RESERVE.order(address(COMP), address(ESS));
        assertEq(COMP.balanceOf(taker), 2e18, "1,000,000 ESS buys 2 COMP");
        assertEq(ESS.balanceOf(address(RESERVE)), reserveEss + 1_000_000e18, "Reserve receives the ESS");
        assertEq(left, 8e18, "order amount decremented");

        vm.warp(block.timestamp + 30 days); // last second of the window: still fillable
        vm.prank(taker);
        RESERVE.swap(address(COMP), address(ESS), 500_000e18);
        assertEq(COMP.balanceOf(taker), 3e18);

        vm.warp(block.timestamp + 1);
        vm.prank(taker);
        vm.expectRevert(bytes("ReserveSwapper: order expired"));
        RESERVE.swap(address(COMP), address(ESS), 500_000e18);

        vm.prank(TIMELOCK);
        RESERVE.registerOrder(address(COMP), address(ESS), price, 7e18);
        vm.prank(taker);
        RESERVE.swap(address(COMP), address(ESS), 500_000e18);
        assertEq(COMP.balanceOf(taker), 4e18, "re-registered order fills again");
    }
}
