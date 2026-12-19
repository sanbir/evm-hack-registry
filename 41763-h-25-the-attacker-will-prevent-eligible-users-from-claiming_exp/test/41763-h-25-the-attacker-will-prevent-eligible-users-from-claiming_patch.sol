// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console.sol";
// Patched copy: vote() reverts once sweeperPool is set, and cancel() scales the
// supply check by params.collectionToken.denomination(). CollectionShutdownFixed
// is unchanged. The control is the PoC's own test.
import {
    Exploit,
    Eth,
    CollectionToken,
    Locker,
    CollectionShutdown
} from "../patch/src/test/41763-h-25-the-attacker-will-prevent-eligible-users-from-claiming.sol";

// Run from this folder: forge test --offline -vv
contract Finding41763PatchTest is Test {
    uint256 internal constant LEWIS_VOTES = 2e18 * 10 ** 4;

    /// Same Exploit.run() against the patched shutdown. vote reverts, so the
    /// 2 ETH credit and the later cancel both roll back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Eth eth = e.eth();
        CollectionToken ct = e.ct();
        CollectionShutdown shutdown = e.shutdown();

        assertEq(eth.balanceOf(address(e)), 2 ether, "seed stays with the attacker");
        assertEq(eth.balanceOf(address(shutdown)), 0, "shutdown starts empty");
        assertEq(ct.balanceOf(address(e)), 1, "attacker holds 1 wei");
        assertEq(ct.denomination(), 4, "denomination starts at 4");

        vm.expectRevert(bytes("ShutdownExecuted"));
        e.run();

        assertEq(eth.balanceOf(address(e)), 2 ether, "2 ETH not taken");
        assertEq(eth.balanceOf(address(shutdown)), 0, "nothing locked in shutdown");
        assertEq(ct.balanceOf(address(e)), 1, "vote transfer rolled back");
        assertEq(ct.denomination(), 4, "denomination unchanged");
        assertEq(shutdown.shutdownVoters(e.nft(), e.lewis()), LEWIS_VOTES, "lewis votes kept");
        assertEq(shutdown.claimable(e.nft(), e.lewis()), 0, "no claim was created or wiped");

        (CollectionToken token, uint96 votes, uint96 quorum, uint96 available, bool canExecute, address pool) =
            shutdown.collectionParams(e.nft());
        assertEq(address(token), address(ct), "voted token kept");
        assertEq(votes, uint96(LEWIS_VOTES), "shutdownVotes unchanged");
        assertEq(quorum, uint96(LEWIS_VOTES), "quorum unchanged");
        assertEq(available, 0, "availableClaim still 0");
        assertFalse(canExecute, "canExecute stays false");
        assertEq(pool, address(0x5555), "sweeper pool stays set");

        console.log("exploit blocked: attacker ETH", eth.balanceOf(address(e)));
        console.log("shutdown ETH", eth.balanceOf(address(shutdown)));
        console.log("lewis votes", shutdown.shutdownVoters(e.nft(), e.lewis()));
        console.log("denomination", ct.denomination());
    }

    /// After execution, vote reverts and Lewis can still claim the 2 ETH.
    /// Before execution, vote still reaches quorum, and cancel still requires the
    /// voted token's supply to exceed MAX_SHUTDOWN_TOKENS * 10 ** denomination.
    function test_patched_claimPaysAndCancelStillChecksSupply() public {
        Eth eth = new Eth();
        CollectionToken ct = new CollectionToken(4);
        Locker locker = new Locker(ct);
        address lewis = address(0x1E715);
        address nft = address(0x721);
        CollectionShutdown shutdown = new CollectionShutdown(locker, eth, lewis);

        ct.mint(lewis, LEWIS_VOTES);
        ct.mint(address(this), 1);
        ct.mint(address(0xBEEF), LEWIS_VOTES - 1);
        shutdown.seed(nft, ct, uint96(LEWIS_VOTES));
        eth.mint(address(this), 2 ether);
        eth.approve(address(shutdown), 2 ether);
        shutdown.creditProceeds(nft, 2 ether);
        ct.approve(address(shutdown), 1);

        vm.expectRevert(bytes("ShutdownExecuted"));
        shutdown.vote(nft);

        assertEq(shutdown.claimable(nft, lewis), 2 ether, "lewis can still claim");
        assertEq(ct.denomination(), 4, "denomination unchanged");
        assertEq(ct.balanceOf(address(this)), 1, "vote did not take the 1 wei");

        vm.prank(lewis);
        uint256 payout = shutdown.claim(nft, lewis);
        assertEq(payout, 2 ether, "claim pays 2 ETH");
        assertEq(eth.balanceOf(lewis), 2 ether, "lewis received 2 ETH");
        assertEq(eth.balanceOf(address(shutdown)), 0, "shutdown paid out");
        assertEq(shutdown.claimable(nft, lewis), 0, "claim consumed");

        // Pre-execution: seed always sets the sweeper, so clear it. vote must
        // still open canExecute, and cancel must still refuse a supply that has
        // not grown past the voted token's denomination.
        ShutdownHarness open = new ShutdownHarness(locker, eth, lewis);
        open.seed(nft, ct, uint96(LEWIS_VOTES));
        open.clearSweeper(nft);
        ct.approve(address(open), 1);
        open.vote(nft);

        (,, , , bool canExecute, address pool) = open.collectionParams(nft);
        assertTrue(canExecute, "vote before execution sets canExecute");
        assertEq(pool, address(0), "sweeper still unset");
        assertEq(ct.denomination(), 4, "token denomination still 4");
        assertEq(ct.totalSupply(), 4e22, "supply is 4e22");

        vm.expectRevert(bytes("InsufficientTotalSupplyToCancel"));
        open.cancel(nft);
        (CollectionToken token,,,,,) = open.collectionParams(nft);
        assertEq(address(token), address(ct), "cancel did not delete params");

        ct.mint(address(this), 1);
        assertEq(ct.totalSupply(), 4e22 + 1, "supply now exceeds the threshold");
        open.cancel(nft);
        (token,,,,,) = open.collectionParams(nft);
        assertEq(address(token), address(0), "grown supply can still cancel");

        console.log("lewis payout", payout);
        console.log("supply at successful cancel", ct.totalSupply());
    }
}

/// seed() always records an executed sweeper. This only clears that field so a
/// pre-execution vote and cancel can be checked. It is not part of the patch.
contract ShutdownHarness is CollectionShutdown {
    constructor(Locker locker_, Eth eth_, address lewis_) CollectionShutdown(locker_, eth_, lewis_) {}

    function clearSweeper(address collection) external {
        _collectionParams[collection].sweeperPool = address(0);
    }
}
