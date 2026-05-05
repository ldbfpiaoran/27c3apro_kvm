import android.os.RecoverySystem;

import java.io.File;

public final class OtaVerify {
    private OtaVerify() {
    }

    public static void main(String[] args) throws Exception {
        if (args.length != 1) {
            System.err.println("Usage: OtaVerify <ota-zip-path>");
            System.exit(2);
        }

        File packageFile = new File(args[0]);
        if (!packageFile.isFile()) {
            System.err.println("FAIL: OTA package does not exist: " + packageFile);
            System.exit(3);
        }

        // 只做签名/完整性验证；不调用 installPackage，也不会触发重启或写分区。
        RecoverySystem.verifyPackage(
                packageFile,
                progress -> System.out.println("progress=" + progress),
                null);

        System.out.println("PASS: RecoverySystem.verifyPackage accepted " + packageFile);
    }
}
