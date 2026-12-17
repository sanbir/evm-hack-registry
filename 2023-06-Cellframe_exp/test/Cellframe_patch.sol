// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./Cellframe_exp.sol";

// Patch verification for the Cellframe LpMigration exploit (June 2023).
//
// The fix (patch/fix.diff): migrate() reads the new pool's blockTimestampLast
// and reverts when that timestamp is the current block, so a flash-loan swap
// cannot set the cell/eth ratio that sizes the protocol's new-CELL deposit.
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/LpMigration.sol) compiled with the on-chain contract's compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is
// the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2023-06-Cellframe_exp -vv

contract CellframePatchTest is Test {
    IERC20 constant WBNB = IERC20(0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c);
    IERC20 constant OLD_CELL = IERC20(0xf3E1449DDB6b218dA2C9463D4594CEccC8934346);
    IERC20 constant NEW_CELL = IERC20(0xd98438889Ae7364c7E2A3540547Fad042FB24642);
    Uni_Pair_V2 constant LP_OLD = Uni_Pair_V2(0x06155034f71811fe0D6568eA8bdF6EC12d04Bed2);
    Uni_Pair_V2 constant LP_NEW = Uni_Pair_V2(0x1c15f4E3fd885a34660829aE692918b4b9C1803d);
    Uni_Router_V2 constant ROUTER = Uni_Router_V2(0x10ED43C718714eb63d5aA57B78B54704E256024E);
    ILpMigration constant MIGRATION = ILpMigration(0xB4E47c13dB187D54839cd1E08422Af57E5348fc1);
    address constant MARKETING = 0xC3b8A652e59d59A71b00808c1FB2432857080Ab8;

    string constant PATCHED_RUNTIME = "patch/runtime/0xb4e47c13db187d54839cd1e08422af57e5348fc1.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 28_708_273);
    }

    function _applyPatch() internal {
        bytes memory code = vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME)));
        vm.etch(address(MIGRATION), code);
    }

    /// Control: the unpatched contract pays the same attack (WBNB profit, protocol CELL spent).
    function test_vulnerable_attackProfits() public {
        uint256 cellBefore = NEW_CELL.balanceOf(address(MIGRATION));
        ContractTest attacker = new ContractTest();
        attacker.testExploit();
        uint256 wbnbAfter = WBNB.balanceOf(address(attacker));
        uint256 cellSpent = cellBefore - NEW_CELL.balanceOf(address(MIGRATION));
        emit log_named_decimal_uint("vulnerable: attacker WBNB", wbnbAfter, 18);
        emit log_named_decimal_uint("vulnerable: migration CELL spent", cellSpent, 18);
        assertGt(wbnbAfter, 200 ether, "vulnerable attack should profit");
        assertGt(cellSpent, 0, "migration CELL should be spent");
    }

    /// The same attack reverts on the patched contract. The migration inventory and the pool stay put.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 cellBefore = NEW_CELL.balanceOf(address(MIGRATION));
        uint256 marketingBefore = OLD_CELL.balanceOf(MARKETING);
        (uint112 reserveWbnb, uint112 reserveCell,) = LP_NEW.getReserves();
        ContractTest attacker = new ContractTest();
        vm.expectRevert(bytes("reserves updated this block"));
        attacker.testExploit();
        assertEq(NEW_CELL.balanceOf(address(MIGRATION)), cellBefore, "migration CELL unchanged");
        assertEq(OLD_CELL.balanceOf(MARKETING), marketingBefore, "marketing old CELL unchanged");
        (uint112 reserveWbnbAfter, uint112 reserveCellAfter,) = LP_NEW.getReserves();
        assertEq(reserveWbnbAfter, reserveWbnb, "new pool WBNB reserve unchanged");
        assertEq(reserveCellAfter, reserveCell, "new pool CELL reserve unchanged");
        assertEq(WBNB.balanceOf(address(attacker)), 0, "attacker holds no WBNB");
        emit log_named_decimal_uint("patched: migration CELL kept", cellBefore, 18);
        emit log_named_decimal_uint("patched: pool WBNB kept", reserveWbnb, 18);
        emit log_named_decimal_uint("patched: pool CELL kept", reserveCell, 18);
    }

    /// An honest holder can still migrate old LP when the new pool has not traded in this block.
    function test_patched_honestMigrationMintsLp() public {
        _applyPatch();
        (uint112 reserveWbnb, uint112 reserveCell, uint32 updatedAt) = LP_NEW.getReserves();
        // The check is "not updated in this block". If the fork block already
        // traded the pool, step one second so a later honest call sees settled reserves.
        if (updatedAt >= block.timestamp) vm.warp(block.timestamp + 1);

        address alice = makeAddr("alice");
        deal(address(WBNB), alice, 1 ether);

        vm.startPrank(alice);
        WBNB.approve(address(ROUTER), type(uint256).max);
        address[] memory path = new address[](2);
        path[0] = address(WBNB);
        path[1] = address(OLD_CELL);
        ROUTER.swapExactTokensForTokensSupportingFeeOnTransferTokens(
            0.5 ether, 0, path, alice, block.timestamp + 100
        );
        OLD_CELL.approve(address(ROUTER), type(uint256).max);
        ROUTER.addLiquidity(
            address(OLD_CELL),
            address(WBNB),
            OLD_CELL.balanceOf(alice),
            WBNB.balanceOf(alice),
            0,
            0,
            alice,
            block.timestamp + 100
        );
        uint256 oldLp = LP_OLD.balanceOf(alice);
        assertGt(oldLp, 0, "alice holds old LP");
        LP_OLD.approve(address(MIGRATION), oldLp);

        uint256 cellBefore = NEW_CELL.balanceOf(address(MIGRATION));
        uint256 newLpBefore = LP_NEW.balanceOf(alice);
        uint256 marketingBefore = OLD_CELL.balanceOf(MARKETING);
        MIGRATION.migrate(oldLp);
        vm.stopPrank();

        uint256 minted = LP_NEW.balanceOf(alice) - newLpBefore;
        uint256 cellSpent = cellBefore - NEW_CELL.balanceOf(address(MIGRATION));
        uint256 oldToMarketing = OLD_CELL.balanceOf(MARKETING) - marketingBefore;
        emit log_named_decimal_uint("honest: new LP minted", minted, 18);
        emit log_named_decimal_uint("honest: CELL spent", cellSpent, 18);
        emit log_named_decimal_uint("honest: old CELL to marketing", oldToMarketing, 18);

        assertGt(minted, 0, "alice receives new LP");
        assertGt(cellSpent, 0, "protocol pairs new CELL");
        assertGt(oldToMarketing, 0, "old CELL goes to marketing");
        // Fork spot is about 1,324 new CELL per WBNB. Alice redeems well under 1 WBNB.
        // The attack's ratio (~66,966) would spend many times this cap.
        uint256 oneWbnbOfSpot = uint256(reserveCell) * 1 ether / uint256(reserveWbnb);
        assertLt(cellSpent, oneWbnbOfSpot, "CELL spend stays inside the unmanipulated spot");
    }
}
