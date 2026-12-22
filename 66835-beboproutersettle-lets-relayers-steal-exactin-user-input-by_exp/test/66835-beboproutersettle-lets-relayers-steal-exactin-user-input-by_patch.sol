// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BebopRouter.settle requires the
// PMM receiver to be the router and the PMM commands to be plain transfers, and applies the
// toAmountAfterFeeSlippage floor to exactIn orders as well as exactOut. This is the fix Bebop
// shipped in bebop-rfqa commit 9db95bc. Everything else, including the Exploit, is unchanged.
import {
    ERC20,
    BebopRouter,
    User,
    Maker,
    Exploit
} from "../patch/src/test/66835-beboproutersettle-lets-relayers-steal-exactin-user-input-by.sol";

// Patch verification for finding 66835 (BebopRouter.settle lets the relayer redirect exactIn output).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66835-beboproutersettle-lets-relayers-steal-exactin-user-input-by_exp.sol.
//
// Run offline: cd 66835-beboproutersettle-lets-relayers-steal-exactin-user-input-by_exp && forge test --offline -vv
contract Finding66835PatchTest is Test {
    ERC20 usdc;
    ERC20 weth;
    User user;
    Maker maker;
    BebopRouter router;

    function setUp() public {
        usdc = new ERC20("USDC", "USDC", 6);
        weth = new ERC20("WETH", "WETH", 18);
        user = new User();
        maker = new Maker();
        router = new BebopRouter();
        usdc.mint(address(user), 1000e6);
        weth.mint(address(maker), 0.5 ether);
    }

    /// Same attack, patched router: the relayer's PMM order sends the maker output to the
    /// relayer, so settle reverts before pulling the user's USDC.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC20 eUsdc = e.usdc();
        ERC20 eWeth = e.weth();

        vm.expectRevert(bytes("InvalidPmmReceiver"));
        e.run();

        assertEq(eUsdc.balanceOf(address(e.user())), 1000e6, "user keeps 1000 USDC");
        assertEq(eWeth.balanceOf(address(e.user())), 0, "user got no WETH (no swap)");
        assertEq(eWeth.balanceOf(address(e)), 0, "relayer got no WETH");
        assertEq(eWeth.balanceOf(address(e.maker())), 0.5 ether, "maker keeps 0.5 WETH");
        assertEq(eUsdc.balanceOf(address(e.router())), 0, "router pulled nothing");
    }

    /// An honest exactIn settle (PMM receiver = router, limitAmount 0) still pays the user
    /// the quoted 0.5 WETH for the 1000 USDC.
    function test_patched_honestExactInSettlePaysUser() public {
        BebopRouter.Order memory order = _order(0);
        _authorize(order);

        router.settle(order, _pmm(0.5 ether, address(router), 0));

        assertEq(usdc.balanceOf(address(user)), 0, "user paid 1000 USDC");
        assertEq(weth.balanceOf(address(user)), 0.5 ether, "user received 0.5 WETH");
        assertEq(weth.balanceOf(address(router)), 0, "router keeps no WETH");
        assertEq(weth.balanceOf(address(maker)), 0, "maker delivered 0.5 WETH");
    }

    /// An honest exactOut settle (limitAmount < 0) still works.
    function test_patched_honestExactOutSettlePaysUser() public {
        BebopRouter.Order memory order = _order(-1000e6);
        _authorize(order);

        router.settle(order, _pmm(0.5 ether, address(router), 0));

        assertEq(weth.balanceOf(address(user)), 0.5 ether, "user received 0.5 WETH");
        assertEq(usdc.balanceOf(address(user)), 0, "user paid 1000 USDC");
    }

    /// The other two vectors from the finding are also closed: a PMM fill that delivers
    /// dust to the router now hits the exactIn floor, and native-delivery commands are rejected.
    function test_patched_underfillAndNativeCommandRejected() public {
        BebopRouter.Order memory order = _order(0);
        _authorize(order);

        vm.expectRevert(bytes("LimitAmountViolation"));
        router.settle(order, _pmm(1, address(router), 0));

        vm.expectRevert(bytes("UnsupportedPmmCommand"));
        router.settle(order, _pmm(0.5 ether, address(router), 1));

        assertEq(usdc.balanceOf(address(user)), 1000e6, "user keeps 1000 USDC");
        assertEq(weth.balanceOf(address(maker)), 0.5 ether, "maker keeps 0.5 WETH");
    }

    function _order(int256 limitAmount) internal view returns (BebopRouter.Order memory) {
        return BebopRouter.Order({
            fromAmount: 1000e6,
            toAmount: 0.5 ether,
            limitAmount: limitAmount,
            fromToken: address(usdc),
            toToken: address(weth),
            tokensOwner: address(user),
            receiver: address(user),
            routerNonce: 1
        });
    }

    function _pmm(uint256 makerAmount, address receiver, uint256 packedCommands)
        internal
        view
        returns (BebopRouter.Pmm memory)
    {
        return BebopRouter.Pmm({
            maker: address(maker),
            takerToken: address(usdc),
            makerToken: address(weth),
            takerAmount: 1000e6,
            makerAmount: makerAmount,
            receiver: receiver,
            packedCommands: packedCommands
        });
    }

    function _authorize(BebopRouter.Order memory order) internal {
        user.commit(router, order);
        user.approve(usdc, address(router), 1000e6);
        maker.approve(weth, address(router));
    }
}
