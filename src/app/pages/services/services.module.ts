import { NgModule } from '@angular/core';
import { RouterModule } from '@angular/router';
import { SharedModule } from '../../shared/shared.module';
import { ServicesPage } from './services.page';

@NgModule({
  imports: [SharedModule, RouterModule.forChild([{ path: '', component: ServicesPage }])],
  declarations: [ServicesPage],
})
export class ServicesPageModule {}
