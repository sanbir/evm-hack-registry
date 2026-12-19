// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// Patched Factory: buyGovernanceTokenERC721DAO holds a reentrancy lock until the
// purchase returns, the guard from Pashov H-01. ERC721DAO, FactoryGuarded, and
// Exploit are unchanged. The control is the PoC's own test.
import "../patch/src/test/41385-h-01-bypassing-maxtokensperuser-limits-for-erc721-dao-pashov.sol";

contract CapBuyer {
    Factory public factory;
    bool public swallow;

    constructor(Factory _factory, bool _swallow) {
        factory = _factory;
        swallow = _swallow;
    }

    function buy(uint256 amount) external {
        factory.buyGovernanceTokenERC721DAO(address(this), amount);
    }

    function onERC721Received(address, address, uint256, bytes calldata) external returns (bytes4) {
        if (swallow) {
            swallow = false;
            try factory.buyGovernanceTokenERC721DAO(address(this), 10) {} catch {}
        }
        return this.onERC721Received.selector;
    }
}

contract Finding41385PatchTest is Test {
    function _fresh() internal returns (ERC721DAO dao, Factory factory) {
        dao = new ERC721DAO();
        factory = new Factory(dao);
        dao.setFactory(address(factory));
        dao.setDetails(15, false);
        factory.setDistribution(100);
    }

    /// Same attack, patched Factory: the hook's second buy reverts, and the
    /// revert unwinds the mint. The buyer holds 0, not 20.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC721DAO dao = e.dao();
        assertEq(dao.maxTokensPerUser(), 15, "max");
        assertEq(dao.balanceOf(address(e)), 0, "start");

        vm.expectRevert(bytes("reentered"));
        e.run();

        assertEq(dao.balanceOf(address(e)), 0, "no tokens minted");
        assertLe(dao.balanceOf(address(e)), dao.maxTokensPerUser(), "cap holds");
        assertEq(dao._tokenIdTracker(), 0, "no ids");
        console.log("patched balance", dao.balanceOf(address(e)));
        console.log("max", dao.maxTokensPerUser());
    }

    /// An honest purchase still mints, the cap still rejects 16, and a receiver
    /// that swallows the nested buy keeps the first 10.
    function test_patched_honestBuyRespectsCap() public {
        (ERC721DAO dao, Factory factory) = _fresh();
        address eoa = address(0xBEEF);
        factory.buyGovernanceTokenERC721DAO(eoa, 10);
        factory.buyGovernanceTokenERC721DAO(eoa, 5);
        assertEq(dao.balanceOf(eoa), 15, "eoa at cap");
        assertEq(dao._tokenIdTracker(), 15, "fifteen ids");
        assertEq(dao.ownerOf(1), eoa, "first id");
        assertEq(dao.ownerOf(15), eoa, "last id");
        vm.expectRevert(abi.encodeWithSelector(ERC721DAO.MaxTokensMintedForUser.selector, eoa));
        factory.buyGovernanceTokenERC721DAO(eoa, 1);
        assertEq(dao.balanceOf(eoa), 15, "over-cap reverted");

        (ERC721DAO dao2, Factory factory2) = _fresh();
        CapBuyer buyer = new CapBuyer(factory2, false);
        buyer.buy(10);
        buyer.buy(5);
        assertEq(dao2.balanceOf(address(buyer)), 15, "contract at cap");
        assertEq(dao2.ownerOf(1), address(buyer), "hook minted id 1");
        assertEq(dao2.ownerOf(15), address(buyer), "hook minted id 15");
        vm.expectRevert(abi.encodeWithSelector(ERC721DAO.MaxTokensMintedForUser.selector, address(buyer)));
        buyer.buy(1);
        assertEq(dao2.balanceOf(address(buyer)), 15, "contract over-cap reverted");
        assertLe(dao2.balanceOf(address(buyer)), dao2.maxTokensPerUser(), "under max");

        (ERC721DAO dao3, Factory factory3) = _fresh();
        CapBuyer re = new CapBuyer(factory3, true);
        re.buy(10);
        assertEq(dao3.balanceOf(address(re)), 10, "swallowed reentry stays at 10");
        assertLe(dao3.balanceOf(address(re)), dao3.maxTokensPerUser(), "swallow under max");
        assertEq(dao3._tokenIdTracker(), 10, "nested mint rolled back");
        console.log("eoa balance", dao.balanceOf(eoa));
        console.log("contract balance", dao2.balanceOf(address(buyer)));
        console.log("swallow balance", dao3.balanceOf(address(re)));
    }
}
