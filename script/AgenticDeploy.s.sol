// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Script.sol";
import "forge-std/console.sol";

import "../src/agentic/Storage.sol";
import "../src/agentic/Core.sol";
import "../src/agentic/Permissions.sol";
import "../src/agentic/Agentic.sol";
import "../src/agentic/Router.sol";
import "../src/agentic/AgenticEngine.sol";
import "../src/interfaces/IAgenticToken.sol";
import "../src/mock/AssetToken.sol";

contract AgenticDeploy is Script {
    function run() external {
        uint256 adminPrivateKey = vm.envUint("PRIVATE_KEY");
        address admin = vm.addr(adminPrivateKey);

        console.log("Deploying with admin:", admin);

        // Mock asset (USDT)
        vm.broadcast(adminPrivateKey);
        AssetToken usdt = new AssetToken("USDT", "USDT", 1_000);

        address feeCollector = admin;

        console.log("USDT address:", address(usdt));
        console.log("Fee collector:", feeCollector);

        // Logic contracts
        vm.broadcast(adminPrivateKey);
        Core core = new Core();

        vm.broadcast(adminPrivateKey);
        Permissions permissions = new Permissions();

        vm.broadcast(adminPrivateKey);
        Agentic agentic = new Agentic();

        console.log("Core address:", address(core));
        console.log("Permissions address:", address(permissions));
        console.log("Agentic logic address:", address(agentic));

        // Router
        vm.broadcast(adminPrivateKey);
        Router router = new Router(
            address(core),
            address(permissions),
            address(agentic),
            "AgenticToken",
            "AGT"
        );

        console.log("Router address:", address(router));

        // Engine
        vm.broadcast(adminPrivateKey);
        AgenticEngine engine = new AgenticEngine(
            address(router),
            address(usdt),
            feeCollector
        );

        console.log("Engine address:", address(engine));

        // Explicit 2-step setup
        vm.startBroadcast(adminPrivateKey);
        IAgenticToken(address(router)).setEngine(address(engine));
        engine.setUpperParamLimits(10, 1000);
        vm.stopBroadcast();

        // JSON output
        string memory json = string(
            abi.encodePacked(
                '{"router":"',
                vm.toString(address(router)),
                '",',
                '"core":"',
                vm.toString(address(core)),
                '",',
                '"permissions":"',
                vm.toString(address(permissions)),
                '",',
                '"agentic":"',
                vm.toString(address(agentic)),
                '",',
                '"engine":"',
                vm.toString(address(engine)),
                '",',
                '"usdt":"',
                vm.toString(address(usdt)),
                '",',
                '"feeCollector":"',
                vm.toString(feeCollector),
                '"}'
            )
        );

        vm.writeFile(
            string.concat(
                vm.projectRoot(),
                "/out/agentic_deployed_addresses.json"
            ),
            json
        );

        console.log("Deployment complete. Addresses saved.");
    }
}
