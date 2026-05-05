import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import java.io.FileDescriptor;

public class AfAlgProbe {
    private static final int AF_ALG = 38;

    public static void main(String[] args) throws Exception {
        FileDescriptor fd = null;
        try {
            // 只验证 shell 域能否触达 AF_ALG；不绑定算法、不执行利用载荷。
            fd = Os.socket(AF_ALG, OsConstants.SOCK_SEQPACKET, 0);
            System.out.println("AF_ALG_SOCKET_OK");
        } catch (ErrnoException e) {
            System.out.println("AF_ALG_SOCKET_ERR errno=" + e.errno + " msg=" + e.getMessage());
        } finally {
            if (fd != null) {
                Os.close(fd);
            }
        }
    }
}
