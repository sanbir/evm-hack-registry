pragma solidity ^0.4.24;

// Patched V00_Marketplace / OriginToken / TokenMigration (patch/fix.diff).
// The control is test/17100-origin-token-migration-marketplace-reference_exp.sol,
// which still deploys the unpatched sources and shows the escrow lock.
// forge-std is not usable at 0.4.x, so this file is cheatcode-free.
import "../patch/src/test/17100-origin-token-migration-marketplace-reference.sol";

contract MarketplaceMigrationPatchTest {
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        bool ok = address(exploit).call(abi.encodeWithSignature("run()"));
        require(!ok, "stale migration should revert");

        // The reverting run rolls the pause and the mint back. Escrow is the
        // original 30 OGN, the old token is not paused, and settlement is possible.
        require(!exploit.oldToken().paused(), "pause persisted");
        require(
            address(exploit.marketplace().tokenAddr()) == address(exploit.oldToken()),
            "token retarget persisted"
        );
        require(
            exploit.oldToken().balanceOf(address(exploit.marketplace())) == 30 ether,
            "escrow balance changed"
        );
        require(
            exploit.newToken().balanceOf(address(exploit.marketplace())) == 0,
            "replacement minted despite revert"
        );
        (, uint256 deposit, ) = exploit.marketplace().listings(0);
        require(deposit == 10 ether, "listing deposit changed");
    }

    function test_patched_migrationRetargetsAndSettles() public {
        uint256 deposit = 10 ether;
        uint256 offerValue = 20 ether;
        OriginToken oldToken = new OriginToken(deposit + offerValue);
        OriginToken newToken = new OriginToken(0);
        V00_Marketplace marketplace = new V00_Marketplace(address(oldToken));

        oldToken.approve(address(marketplace), deposit + offerValue);
        marketplace.createListing(bytes32("listing"), deposit, address(this));
        marketplace.makeOffer(
            0,
            bytes32("offer"),
            0,
            address(0),
            0,
            offerValue,
            IERC20(address(oldToken)),
            address(0)
        );
        marketplace.acceptOffer(0, 0, bytes32("accept"));
        require(oldToken.balanceOf(address(marketplace)) == deposit + offerValue, "escrow not funded");

        // The token owner cannot retarget by calling the marketplace directly.
        bool hijack = address(marketplace).call(
            abi.encodeWithSignature("migrateToken(address)", address(newToken))
        );
        require(!hijack, "unapproved caller retargeted escrow");

        TokenMigration migration = new TokenMigration(oldToken, newToken);
        newToken.transferOwnership(address(migration));
        require(oldToken.approvedMigration() == address(migration), "migration not approved");
        require(oldToken.approvedSuccessor() == address(newToken), "successor not approved");

        oldToken.pause();
        migration.migrateAccount(address(marketplace));
        migration.finish(address(this));

        require(address(marketplace.tokenAddr()) == address(newToken), "tokenAddr not retargeted");
        (,,, address currency,,,,,) = marketplace.offers(0, 0);
        require(currency == address(newToken), "offer currency not retargeted");
        require(newToken.balanceOf(address(marketplace)) == deposit + offerValue, "replacement not minted");

        bool finalized = address(marketplace).call(
            abi.encodeWithSignature("finalize(uint256,uint256,bytes32)", uint256(0), uint256(0), bytes32("f"))
        );
        require(finalized, "finalize on successor failed");
        require(newToken.balanceOf(address(this)) == offerValue, "seller not paid in successor");

        bool withdrawn = address(marketplace).call(
            abi.encodeWithSignature(
                "withdrawListing(uint256,address,bytes32)",
                uint256(0),
                address(this),
                bytes32("w")
            )
        );
        require(withdrawn, "withdraw on successor failed");
        require(newToken.balanceOf(address(this)) == deposit + offerValue, "deposit not returned");
        require(newToken.balanceOf(address(marketplace)) == 0, "successor escrow left behind");
        require(oldToken.paused(), "old token was unpaused");
        require(oldToken.balanceOf(address(marketplace)) == deposit + offerValue, "obsolete balance moved");
    }

    function test_patched_unmigratedSettlementStillWorks() public {
        OriginToken token = new OriginToken(30 ether);
        V00_Marketplace marketplace = new V00_Marketplace(address(token));
        token.approve(address(marketplace), 30 ether);
        marketplace.createListing(bytes32("listing"), 10 ether, address(this));
        marketplace.makeOffer(0, bytes32("offer"), 0, address(0), 0, 20 ether, IERC20(address(token)), address(0));
        marketplace.acceptOffer(0, 0, bytes32("accept"));

        bool finalized = address(marketplace).call(
            abi.encodeWithSignature("finalize(uint256,uint256,bytes32)", uint256(0), uint256(0), bytes32("f"))
        );
        require(finalized, "finalize failed");
        require(token.balanceOf(address(this)) == 20 ether, "seller not paid");

        bool withdrawn = address(marketplace).call(
            abi.encodeWithSignature("withdrawListing(uint256,address,bytes32)", uint256(0), address(this), bytes32("w"))
        );
        require(withdrawn, "withdraw failed");
        require(token.balanceOf(address(this)) == 30 ether, "deposit not returned");
        require(token.balanceOf(address(marketplace)) == 0, "escrow left behind");
    }
}
