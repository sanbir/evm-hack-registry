// SPDX-License-Identifier: MIT
pragma solidity ^0.8.8;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched copy: a new position takes id = (++counter) instead of totalSupply() + 1.
// The Exploit and its collision checks are unchanged.
import "../patch/src/test/24902-h-02-timeswapv.sol";

// Patch verification for finding 24902 (Timeswap V2 liquidity tokenId collision).
// The control (the collision succeeds on the original code) is the PoC's own test,
// test/24902-h-02-timeswapv_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract TimeswapLiquidityTokenIdPatchTest is Test {
    address constant VICTIM = address(0x5151);

    /// Same run() as the PoC. C is assigned id 3, so the collision require reverts
    /// and every mint and the burn are rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        TimeswapV2LiquidityToken lt = exploit.lt();

        vm.expectRevert(bytes("expected collision on tokenId 2"));
        exploit.run();

        assertEq(exploit.idA(), 0, "idA not stored");
        assertEq(exploit.idB(), 0, "idB not stored");
        assertEq(exploit.idC(), 0, "idC not stored");
        assertEq(lt.totalSupply(), 0, "no id left enumerated");
        assertEq(lt.balanceOf(VICTIM, 2), 0, "victim holds nothing under id 2");
        assertEq(lt.balanceOf(address(exploit), 2), 0, "attacker holds nothing under id 2");
        assertEq(lt.idTotalSupply(2), 0, "id 2 supply is not B + C");
        (address regToken0,,,) = lt._timeswapV2LiquidityTokenPositions(2);
        assertEq(regToken0, address(0), "registry[2] was not overwritten");
        console2.log("rolled back: totalSupply", lt.totalSupply());
        console2.log("victim id2", lt.balanceOf(VICTIM, 2));
    }

    /// Honest mint, full burn, and remint. A new pair after the burn gets id 3.
    /// The burned pair keeps its own id, and adding to a live pair does not mint a new one.
    function test_patched_distinctIdsAfterBurn() public {
        TimeswapV2LiquidityToken lt = new TimeswapV2LiquidityToken();
        uint256 strike = 1e18;
        uint256 maturity = 2_000_000_000;

        lt.mint(MintParam(address(0xA0), address(0xA1), strike, maturity, address(this), 100));
        lt.mint(MintParam(address(0xB0), address(0xB1), strike, maturity, VICTIM, 100));
        uint256 idA = lt.idOf(address(0xA0), address(0xA1), strike, maturity);
        uint256 idB = lt.idOf(address(0xB0), address(0xB1), strike, maturity);
        assertEq(idA, 1, "A is id 1");
        assertEq(idB, 2, "B is id 2");
        assertEq(lt.totalSupply(), 2);

        lt.burn(BurnParam(address(0xA0), address(0xA1), strike, maturity, address(this), 100));
        assertEq(lt.totalSupply(), 1, "full burn of A drops totalSupply");
        assertEq(lt.balanceOf(address(this), 1), 0);
        assertEq(lt.idTotalSupply(1), 0);
        assertEq(lt.idOf(address(0xA0), address(0xA1), strike, maturity), 1, "A keeps its id");
        assertEq(lt.balanceOf(VICTIM, 2), 100, "B balance unchanged");
        (address regB,,,) = lt._timeswapV2LiquidityTokenPositions(2);
        assertEq(regB, address(0xB0), "registry[2] still B");

        lt.mint(MintParam(address(0xC0), address(0xC1), strike, maturity, address(this), 100));
        uint256 idC = lt.idOf(address(0xC0), address(0xC1), strike, maturity);
        assertEq(idC, 3, "C is a new id");
        assertTrue(idC != idB, "C does not collide with B");
        (address regC,,,) = lt._timeswapV2LiquidityTokenPositions(3);
        assertEq(regC, address(0xC0));
        (address regB2,,,) = lt._timeswapV2LiquidityTokenPositions(2);
        assertEq(regB2, address(0xB0), "registry[2] still B after C");
        assertEq(lt.balanceOf(VICTIM, 2), 100);
        assertEq(lt.balanceOf(address(this), 2), 0, "attacker has no id 2");
        assertEq(lt.balanceOf(address(this), 3), 100);
        assertEq(lt.idTotalSupply(2), 100, "id 2 is only B");
        assertEq(lt.idTotalSupply(3), 100, "id 3 is only C");
        assertEq(lt.totalSupply(), 2);

        lt.mint(MintParam(address(0xA0), address(0xA1), strike, maturity, address(this), 25));
        assertEq(lt.idOf(address(0xA0), address(0xA1), strike, maturity), 1, "remint of A reuses id 1");
        assertEq(lt.balanceOf(address(this), 1), 25);
        assertEq(lt.idTotalSupply(1), 25);
        assertEq(lt.totalSupply(), 3, "A is enumerated again");
        assertEq(lt.balanceOf(VICTIM, 2), 100);
        assertEq(lt.idTotalSupply(3), 100);

        lt.mint(MintParam(address(0xB0), address(0xB1), strike, maturity, VICTIM, 40));
        assertEq(lt.idOf(address(0xB0), address(0xB1), strike, maturity), 2, "adding to B reuses id 2");
        assertEq(lt.balanceOf(VICTIM, 2), 140);
        assertEq(lt.idTotalSupply(2), 140);
        assertEq(lt.totalSupply(), 3, "no new id for an existing position");
        console2.log("ids", idA, idB, idC);
        console2.log("B balance after top-up", lt.balanceOf(VICTIM, 2));
        console2.log("totalSupply", lt.totalSupply());
    }
}
