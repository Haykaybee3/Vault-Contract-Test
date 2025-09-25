//SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import "forge-std/Test.sol";
import "forge-std/console.sol";
import "../src/Vault.sol";
import "@openzeppelin/token/ERC20/ERC20.sol";

contract MockERC20 is ERC20 {
    constructor(string memory name, string memory symbol) ERC20(name, symbol) {}

    function mint(address _to, uint256 amount) external {
        _mint(_to, amount);
    }

    function burn(address _from, uint256 amount) external {
        _burn(_from, amount);
    }
}

contract VaultTest is Test {
    // ================ State Variable ================
    Vault public vault;
    MockERC20 public token;

    address public owner = address(0x1);
    address public jvc = address(0x2);
    address public ife = address(0x3);
    address public susan = address(0x4);

    uint256 public constant INITIAL_BALANCE = 1000e18;
    uint256 public constant INITIAL_FEE = 100; //1%

    event Deposit(address indexed user, uint256 assets, uint256 shares);
    event Withdraw(address indexed user, uint256 assets, uint256 shares);
    event FeesWithdrawn(address indexed owner, uint256 amount);
    event FeeRateUpdated(uint256 oldRate, uint256 newRate);
    event EmergencyWithdraw(address indexed user, uint256 assets);
    event EmergencyModeOn(bool on);

    function setUp() public {
        // Deploy Token
        token = new MockERC20("Vault Token", "MOCK");

        //Deploy Vault
        vault = new Vault(address(token), INITIAL_FEE, owner);

        //MInt initail Balance
        token.mint(jvc, INITIAL_BALANCE);
        token.mint(ife, INITIAL_BALANCE);
        token.mint(susan, INITIAL_BALANCE);

        // Set Approval
        vm.prank(jvc);
        token.approve(address(vault), type(uint256).max);

        vm.prank(ife);
        token.approve(address(vault), type(uint256).max);

        vm.prank(susan);
        token.approve(address(vault), type(uint256).max);
    }

    function testConstructor() public {
        assertEq(vault.owner(), owner);
        assertEq(vault.feeRate(), INITIAL_FEE);
        assertEq(address(vault.asset()), address(token));
        assertEq(vault.totalSupply(), 0);
        assertEq(vault.totalAssets(), 0);
    }

    function testConvertToShares() public {
        //1:1 ratio
        assertEq(vault.convertToShares(100e18), 100e18);
        assertEq(vault.convertToShares(50e18), 50e18);

        vm.prank(jvc);
        assertEq(vault.convertToShares(150e18), 150e18);
    }
    //============DEPOSIT TESTS =============
    function testPreviewDeposit() public {
        uint256 assets = 100e18;
        uint256 expectedShare = vault.previewDeposit(assets);
        assertEq(vault.previewDeposit(assets), expectedShare);
    }
    function testPreviewWithdraw() public {
        vm.prank(jvc);
        vault.deposit(200e18, jvc);

        uint256 assetsToWithdraw = 100e18;
        uint256 shares = vault.previewWithdraw(assetsToWithdraw);
        uint256 expectedShares = (assetsToWithdraw * vault.totalSupply() + vault.totalAssets() - 1 ) / vault.totalAssets();
        assertEq(shares, expectedShares, "previewWithdraw matches formula");

        uint256 assetsFromShares = vault.convertToAssets(shares);
        assertApproxEqAbs(
            assetsFromShares,
            assetsToWithdraw,
            1,
            "previewWithdraw equals convertToAssets"
        );
    }
    function testDeposit() public {
        uint256 depositAmount = 100e18;

        vm.expectEmit(true, true, false, true);
        emit Deposit(jvc, depositAmount, depositAmount);

        //Perform call
        vm.prank(jvc);
        uint256 shares = vault.deposit(depositAmount, jvc);

        assertEq(shares, depositAmount);
        assertEq(vault.balanceOf(jvc), depositAmount);
        assertEq(vault.totalSupply(), depositAmount);
        assertEq(vault.totalAssets(), depositAmount);
        assertEq(token.balanceOf(jvc), INITIAL_BALANCE - depositAmount);
        assertEq(token.balanceOf(address(vault)), depositAmount);
    }
    function testFuzzDeposit(uint256 amount) public {
        amount = bound(amount, 1000, INITIAL_BALANCE);

        vm.prank(ife);
        uint256 shares = vault.deposit(amount, ife);

        assertEq(vault.balanceOf(ife), shares);
        assertEq(vault.totalSupply(), shares);
        assertEq(vault.totalAssets(), amount);
    }
    function testDepositSuccess() public {
        vm.prank(jvc);
        uint256 shares = vault.deposit(200e18, jvc);

        assertEq(shares, 200e18, "shares equal deposit");
        assertEq(vault.balanceOf(jvc), 200e18, "jvc balance updated");
        assertEq(vault.totalSupply(), 200e18, "totalSupply updated");
        assertEq(vault.totalAssets(), 200e18, "totalAssets updated");
        assertEq(
            token.balanceOf(jvc),
            INITIAL_BALANCE - 200e18,
            "jvc assets reduced"
        );
    }
    function testRevertWhenDepositZero() public {
        vm.prank(jvc);
        vm.expectRevert(Vault.ZeroAmount.selector);
        vault.deposit(0, jvc);
    }
    function testRevertWhenFirstDepositBelowMinimum() public {
        vm.prank(jvc);
        vm.expectRevert(Vault.InsufficientShares.selector);
        vault.deposit(999, jvc);
    }
    //============DEPOSIT ATTACK TESTS ============= i noticed a # bug here
    function testDepositAttack() public {
        assertEq(vault.totalAssets(), 0, "Initial totalAssets zero");
        assertEq(
            token.balanceOf(address(vault)),
            0,
            "Initial real balance zero"
        );

        vm.prank(jvc);
        token.transfer(address(vault), 1e18);
        assertEq(
            token.balanceOf(address(vault)),
            1e18,
            "Real balance increased after deposit"
        );
        assertEq(vault.totalAssets(), 0, "totalAssets unchanged after deposit"); //Mismatch
        vm.prank(ife);
        vault.deposit(1e18, ife);

        assertEq(vault.totalAssets(), 1e18, "totalAssets after deposit");
        assertEq(
            token.balanceOf(address(vault)),
            2e18,
            "Real balance after deposit (includes deposit)"
        ); // Mismatch

        // Withdraw all
        vm.prank(ife);
        vault.withdraw(1e18, ife, ife);

        assertEq(vault.totalAssets(), 0, "totalAssets zero after withdraw");
        assertEq(
            token.balanceOf(address(vault)),
            1e18 + ((1e18 * INITIAL_FEE) / 10000),
            "Real balance still has deposit + fee left"
        ); // tokens stranded!
    }
    //============WITHDRAW TESTS =============
    function testWithdrawSuccess() public {
        vm.prank(jvc);
        vault.deposit(200e18, jvc);

        uint256 sharesBefore = vault.balanceOf(jvc);
        uint256 totalSupplyBefore = vault.totalSupply();
        uint256 vaultAssetsBefore = vault.totalAssets();

        uint256 sharesToBurn = vault.previewWithdraw(100e18);
        uint256 expectedFee = (100e18 * INITIAL_FEE) / 10000;
        uint256 expectedAssetsAfterFee = 100e18 - expectedFee;

        vm.expectEmit(true, true, false, true);
        emit Withdraw(jvc, expectedAssetsAfterFee, sharesToBurn);

        vm.prank(jvc);
        uint256 returnedShares = vault.withdraw(100e18, jvc, jvc);

        assertEq(returnedShares, sharesToBurn, "returned shares");
        assertEq(
            vault.balanceOf(jvc),
            sharesBefore - sharesToBurn,
            "jvc shares balance reduced"
        );
        assertEq(
            vault.totalSupply(),
            totalSupplyBefore - sharesToBurn,
            "totalSupply reduced"
        );
        assertEq(
            vault.totalAssets(),
            vaultAssetsBefore - 100e18,
            "totalAssets reduced by withdraw amount"
        );

        uint256 expectedUserBalance = INITIAL_BALANCE -
            200e18 +
            expectedAssetsAfterFee;
        assertEq(
            token.balanceOf(jvc),
            expectedUserBalance,
            "jvc assets increased by withdraw amount"
        );
        assertEq(
            vault.accumulatedFees(),
            expectedFee,
            "accumulated fees increased by added fee"
        );
    }
    function testRevertWhenWithdrawUnauthorized() public {
        vm.prank(jvc);
        vault.deposit(200e18, jvc);

        vm.prank(ife);
        vm.expectRevert(Vault.Unauthorized.selector);
        vault.withdraw(50e18, ife, jvc);
    }
    function testRevertWhenWithdrawMoreThanBalance() public {
        vm.prank(jvc);
        vault.deposit(50e18, jvc);

        vm.prank(jvc);
        vm.expectRevert(Vault.InsufficientShares.selector);
        vault.withdraw(100e18, jvc, jvc);
    }
    function testRevertWhenWithdrawZero() public {
        vm.prank(jvc);
        vault.deposit(50e18, jvc);
        vm.prank(jvc);
        vm.expectRevert(Vault.ZeroAmount.selector);
        vault.withdraw(0, jvc, jvc);
    }
    function testWithdrawFee() public {
        vm.prank(jvc);
        vault.deposit(100e18, jvc);
        vm.prank(jvc);
        vault.withdraw(50e18, jvc, jvc);

        uint256 ownerBalanceBefore = token.balanceOf(owner);
        uint256 expectedFees = vault.accumulatedFees();

        vm.expectEmit(true, true, false, true);
        emit FeesWithdrawn(owner, expectedFees);

        vm.prank(owner);
        vault.withdrawFees();

        assertEq(
            token.balanceOf(owner),
            ownerBalanceBefore + expectedFees,
            "owner balance increased by fees"
        );
        assertEq(vault.accumulatedFees(), 0, "accumulated fees reset");

        vm.prank(ife);
        vm.expectRevert("Ownable: caller is not the owner");
        vault.withdrawFees();
    }
    //============PAUSE TESTS =============
    function testPauseByOwner() public {
        vm.prank(owner);
        vault.pause();
        assertEq(vault.paused(), true, "vault is paused");
    }
    function testUnpauseByOwner() public {
        vm.prank(owner);
        vault.pause();
        assertEq(vault.paused(), true, "vault is paused");

        vm.prank(owner);
        vault.unpause();
        assertEq(vault.paused(), false, "vault is unpaused");

        vm.prank(susan);
        vault.deposit(100e18, susan);
        assertEq(
            vault.totalAssets(),
            100e18,
            "Deposit successful after unpause"
        );
    }
    function testRevertWhenPauseNotOwner() public {
        vm.prank(jvc);
        vm.expectRevert("Ownable: caller is not the owner");
        vault.pause();
    }
    //============EMERGENCY MODE TESTS =============
    function testActivateEmergencyByOwner() public {
        vm.prank(owner);
        vault.enableEmergencyMode();
        assertEq(vault.emergencyMode(), true, "emergency mode active");
    }
    function testRevertWhenActivateEmergencyNotOwner() public {
        vm.prank(ife);
        vm.expectRevert("Ownable: caller is not the owner");
        vault.enableEmergencyMode();
    }
    //============FEE TESTS =============
    function testSetFeeByOwner() public {
        uint256 oldRate = vault.feeRate();
        uint256 newRate = 200;
        vm.expectEmit(false, false, false, true);
        emit FeeRateUpdated(oldRate, newRate);
        vm.prank(owner);
        vault.setFeeRate(newRate);
        assertEq(vault.feeRate(), newRate, "Fee rate updated");
    }
    function testWithdrawZeroFees() public {
        vm.prank(owner);
        vm.expectRevert(Vault.ZeroAmount.selector);
        vault.withdrawFees();
    }
    function testRevertWhenSetFeeNotOwner() public {
        vm.prank(ife);
        vm.expectRevert("Ownable: caller is not the owner");
        vault.setFeeRate(100);
    }
    function testSetFeeToZeroAndMax() public {
        vm.prank(owner);
        vault.setFeeRate(0);
        assertEq(vault.feeRate(), 0, "Fee set to zero");

        vm.prank(jvc);
        vault.deposit(100e18, jvc);
        vm.prank(jvc);
        vault.withdraw(50e18, jvc, jvc);
        assertEq(vault.accumulatedFees(), 0, "No fees accumulated");

        vm.prank(owner);
        vault.setFeeRate(1000);
        assertEq(vault.feeRate(), 1000, "Fee set to max");

        vm.prank(owner);
        vm.expectRevert(Vault.InvalidFeeRate.selector);
        vault.setFeeRate(1001);
    }
    function testDepositWithdrawFeeCollection() public {
        vm.prank(jvc);
        vault.deposit(100e18, jvc);
        assertEq(vault.balanceOf(jvc), 100e18, "jvc shares");
        assertEq(token.balanceOf(jvc), INITIAL_BALANCE - 100e18, "jvc tokens");

        vm.prank(ife);
        vault.deposit(200e18, ife);
        assertEq(vault.balanceOf(ife), 200e18, "ife shares");
        assertEq(token.balanceOf(ife), INITIAL_BALANCE - 200e18, "ife tokens");

        assertEq(vault.totalSupply(), 300e18, "totalSupply");
        assertEq(vault.totalAssets(), 300e18, "totalAssets");

        uint256 expectedFee = (50e18 * INITIAL_FEE) / 10000;
        uint256 assetsAfterFee = 50e18 - expectedFee;

        vm.expectEmit(true, true, false, true);
        emit Withdraw(jvc, assetsAfterFee, 50e18);

        vm.prank(jvc);
        vault.withdraw(50e18, jvc, jvc);

        assertEq(vault.balanceOf(jvc), 50e18, "jvc shares reduced");
        assertEq(vault.totalSupply(), 250e18, "totalSupply reduced");
        assertEq(vault.totalAssets(), 250e18, "totalAssets reduced");
        assertEq(
            token.balanceOf(jvc),
            INITIAL_BALANCE - 100e18 + assetsAfterFee,
            "jvc tokens"
        );
        assertEq(vault.accumulatedFees(), expectedFee, "Fees accumulated");

        uint256 ownerBalanceBefore = token.balanceOf(owner);

        vm.expectEmit(true, false, false, true);
        emit FeesWithdrawn(owner, expectedFee);

        vm.prank(owner);
        vault.withdrawFees();

        assertEq(
            token.balanceOf(owner),
            ownerBalanceBefore + expectedFee,
            "Owner received fees"
        );
        assertEq(vault.accumulatedFees(), 0, "Fees reset");
    }
    //============PAUSE AND EMERGENCY MODE TESTS =============
    function testPauseAndEmergencyWithdraw() public {
        vm.prank(jvc);
        vault.deposit(100e18, jvc);

        vm.prank(owner);
        vault.pause();
        assertEq(vault.paused(), true, "Vault paused");

        vm.prank(jvc);
        vm.expectRevert("Pausable: paused");
        vault.deposit(50e18, jvc);

        vm.prank(jvc);
        vm.expectRevert("Pausable: paused");
        vault.withdraw(50e18, jvc, jvc);

        vm.prank(owner);
        vault.enableEmergencyMode();
        assertEq(vault.emergencyMode(), true, "Emergency mode active");

        uint256 userShares = vault.balanceOf(jvc);
        uint256 expectedAssets = vault.convertToAssets(userShares);

        vm.expectEmit(true, false, false, true);
        emit EmergencyWithdraw(jvc, expectedAssets);

        vm.prank(jvc);
        vault.emergencyWithdraw();

        assertEq(vault.balanceOf(jvc), 0, "User shares burned");
        assertEq(vault.totalSupply(), 0, "Total supply zero");
        assertEq(vault.totalAssets(), 0, "Total assets zero");
        assertEq(
            token.balanceOf(jvc),
            INITIAL_BALANCE,
            "User received assets, no fees"
        );
    }
    function testDepositRedeemEmergencyWithdraw() public {
        vm.prank(jvc);
        vault.deposit(100e18, jvc);

        vm.prank(ife);
        vault.deposit(200e18, ife);

        uint256 assets = vault.convertToAssets(100e18);
        uint256 fee = (assets * INITIAL_FEE) / 10000;
        uint256 assetsAfterFee = assets - fee;

        vm.expectEmit(true, true, false, true);
        emit Withdraw(ife, assetsAfterFee, 100e18);

        vm.prank(ife);
        vault.redeem(100e18, ife, ife);

        assertEq(vault.balanceOf(ife), 100e18, "ife shares reduced");
        assertEq(
            token.balanceOf(ife),
            INITIAL_BALANCE - 200e18 + assetsAfterFee,
            "ife tokens"
        );

        vm.prank(owner);
        vault.enableEmergencyMode();

        uint256 jvcAssets = vault.convertToAssets(100e18);
        vm.expectEmit(true, false, false, true);
        emit EmergencyWithdraw(jvc, jvcAssets);

        vm.prank(jvc);
        vault.emergencyWithdraw();

        assertEq(vault.balanceOf(jvc), 0, "jvc shares zero");
        assertEq(token.balanceOf(jvc), INITIAL_BALANCE, "jvc full assets");

        uint256 ifeAssets = vault.convertToAssets(100e18);
        vm.expectEmit(true, false, false, true);
        emit EmergencyWithdraw(ife, ifeAssets);

        vm.prank(ife);
        vault.emergencyWithdraw();

        assertEq(vault.balanceOf(ife), 0, "ife shares zero");
        assertEq(
            token.balanceOf(ife),
            INITIAL_BALANCE - 200e18 + assetsAfterFee + ifeAssets,
            "ife full assets"
        );
        assertEq(vault.totalSupply(), 0, "Vault empty");
        assertEq(vault.totalAssets(), 0, "No assets left");
    }
    function testDepositDuringEmergencyMode() public {
        vm.prank(owner);
        vault.enableEmergencyMode();

        vm.prank(jvc);
        uint256 shares = vault.deposit(100e18, jvc);
        assertEq(shares, 100e18);
        assertEq(vault.balanceOf(jvc), 100e18);
        assertEq(vault.totalAssets(), 100e18);
    }
    //============MULTIPLE USERS TESTS =============
    function testThreeUsersDepositing() public {
        vm.prank(jvc);
        vault.deposit(100e18, jvc);

        vm.prank(ife);
        vault.deposit(200e18, ife);

        vm.prank(susan);
        vault.deposit(300e18, susan);

        assertEq(vault.balanceOf(jvc), 100e18, "jvc shares");
        assertEq(vault.balanceOf(ife), 200e18, "ife shares");
        assertEq(vault.balanceOf(susan), 300e18, "susan shares");
        assertEq(vault.totalSupply(), 600e18, "totalSupply");
        assertEq(vault.totalAssets(), 600e18, "totalAssets");
        assertEq(
            vault.convertToAssets(100e18),
            100e18,
            "jvc assets proportional"
        );
        assertEq(
            vault.convertToAssets(200e18),
            200e18,
            "ife assets proportional"
        );
        assertEq(
            vault.convertToAssets(300e18),
            300e18,
            "susan assets proportional"
        );
    }

    function testOneUserWithdraws() public {
        vm.prank(jvc);
        vault.deposit(100e18, jvc);

        vm.prank(ife);
        vault.deposit(200e18, ife);

        vm.prank(susan);
        vault.deposit(300e18, susan);

        uint256 assets = 50e18;
        uint256 fee = (assets * INITIAL_FEE) / 10000;
        uint256 assetsAfterFee = assets - fee;

        vm.expectEmit(true, true, false, true);
        emit Withdraw(jvc, assetsAfterFee, 50e18);

        vm.prank(jvc);
        vault.withdraw(assets, jvc, jvc);

        assertEq(vault.balanceOf(jvc), 50e18, "jvc shares reduced");
        assertEq(vault.balanceOf(ife), 200e18, "ife shares unaffected");
        assertEq(vault.balanceOf(susan), 300e18, "susan shares unaffected");
        assertEq(vault.totalSupply(), 550e18, "totalSupply reduced");
        assertEq(vault.totalAssets(), 550e18, "totalAssets reduced");
    }
    function testFuzzMultipleUsers(
        uint256 jvcDeposit,
        uint256 ifeDeposit,
        uint256 susanWithdraw
    ) public {
        jvcDeposit = bound(jvcDeposit, 1000, INITIAL_BALANCE);
        ifeDeposit = bound(ifeDeposit, 1000, INITIAL_BALANCE);
        susanWithdraw = bound(susanWithdraw, 0, INITIAL_BALANCE / 2);

        vm.prank(jvc);
        vault.deposit(jvcDeposit, jvc);

        vm.prank(ife);
        vault.deposit(ifeDeposit, ife);

        vm.prank(susan);
        vault.deposit(INITIAL_BALANCE, susan);

        uint256 susanShares = vault.balanceOf(susan);
        uint256 sharesForWithdraw = vault.previewWithdraw(susanWithdraw);
        if (susanWithdraw > 0 && susanShares >= sharesForWithdraw) {
            vm.prank(susan);
            vault.withdraw(susanWithdraw, susan, susan);
        }

        assertEq(vault.balanceOf(jvc), jvcDeposit, "jvc shares");
        assertEq(vault.balanceOf(ife), ifeDeposit, "ife shares");
        assertEq(
            vault.totalSupply(),
            jvcDeposit + ifeDeposit + vault.balanceOf(susan),
            "totalSupply"
        );
    }
    function testChainedScenario() public {
        vm.prank(jvc);
        vault.deposit(500e18, jvc);

        vm.prank(ife);
        vault.deposit(100e18, ife);

        uint256 jvcWithdrawFee = (100e18 * INITIAL_FEE) / 10000;
        uint256 jvcAssetsAfterFee = 100e18 - jvcWithdrawFee;

        vm.expectEmit(true, true, false, true);
        emit Withdraw(jvc, jvcAssetsAfterFee, 100e18);

        vm.prank(jvc);
        vault.withdraw(100e18, jvc, jvc);

        vm.prank(susan);
        vault.deposit(700e18, susan);

        uint256 ifeAssets = vault.convertToAssets(50e18);
        uint256 ifeFee = (ifeAssets * INITIAL_FEE) / 10000;
        uint256 ifeAssetsAfterFee = ifeAssets - ifeFee;

        vm.expectEmit(true, true, false, true);
        emit Withdraw(ife, ifeAssetsAfterFee, 50e18);

        vm.prank(ife);
        vault.redeem(50e18, ife, ife);

        uint256 totalFees = jvcWithdrawFee + ifeFee;

        vm.expectEmit(true, false, false, true);
        emit FeesWithdrawn(owner, totalFees);

        vm.prank(owner);
        vault.withdrawFees();

        assertEq(vault.balanceOf(jvc), 400e18, "jvc shares");
        assertEq(vault.balanceOf(ife), 50e18, "ife shares");
        assertEq(vault.balanceOf(susan), 700e18, "susan shares");
        assertEq(vault.totalSupply(), 1150e18, "totalSupply");
        assertEq(vault.totalAssets(), 1150e18, "totalAssets");
        assertEq(vault.accumulatedFees(), 0, "Fees reset");
        assertEq(token.balanceOf(owner), totalFees, "Owner fees");
        assertEq(
            token.balanceOf(jvc),
            INITIAL_BALANCE - 500e18 + jvcAssetsAfterFee,
            "jvc balance"
        );
        assertEq(
            token.balanceOf(ife),
            INITIAL_BALANCE - 100e18 + ifeAssetsAfterFee,
            "ife balance"
        );
        assertEq(
            token.balanceOf(susan),
            INITIAL_BALANCE - 700e18,
            "susan balance"
        );
    }
    //============REDEEM TESTS =============
    function testRedeemSuccess() public {
        vm.prank(jvc);
        vault.deposit(200e18, jvc);

        uint256 sharesToRedeem = 100e18;
        uint256 assets = vault.convertToAssets(sharesToRedeem);
        uint256 expectedFee = (assets * INITIAL_FEE) / 10000;
        uint256 expectedAssetsAfterFee = assets - expectedFee;

        vm.expectEmit(true, true, false, true);
        emit Withdraw(jvc, expectedAssetsAfterFee, sharesToRedeem);

        vm.prank(jvc);
        uint256 returnedAssets = vault.redeem(sharesToRedeem, jvc, jvc);

        assertEq(returnedAssets, assets, "Returned assets match");
        assertEq(vault.balanceOf(jvc), 100e18, "Shares reduced");
        assertEq(vault.totalSupply(), 100e18, "Total supply reduced");
        assertEq(vault.totalAssets(), 100e18, "Total assets reduced");
        assertEq(
            token.balanceOf(jvc),
            INITIAL_BALANCE - 200e18 + expectedAssetsAfterFee,
            "User tokens increased after fee"
        );
        assertEq(vault.accumulatedFees(), expectedFee, "Fees accumulated");
    }
    function testRedeemReverts() public {
        vm.prank(jvc);
        vault.deposit(50e18, jvc);

        vm.prank(jvc);
        vm.expectRevert(Vault.ZeroShares.selector);
        vault.redeem(0, jvc, jvc);

        vm.prank(jvc);
        vm.expectRevert(Vault.InsufficientShares.selector);
        vault.redeem(100e18, jvc, jvc);
    }
}
