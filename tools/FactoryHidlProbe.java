import vendor.tcl.factory.V1_0.IFactory;

public class FactoryHidlProbe {
    public static void main(String[] args) throws Exception {
        try {
            // 只测试 shell 域是否能绑定 TCL factory HAL，不调用会写入或重启的接口。
            IFactory factory = IFactory.getService();
            System.out.println("FACTORY_BIND_OK " + (factory != null));
            if (factory != null) {
                System.out.println("FACTORY_GET_PROP " + factory.doGet_property("ro.product.model", "fallback"));
            }
        } catch (Throwable t) {
            System.out.println("FACTORY_BIND_ERR " + t.getClass().getName() + ": " + t.getMessage());
        }
    }
}
